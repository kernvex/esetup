#!/usr/bin/env bash
# setup.sh, driven against staged copies of this repo.
#
#   bash tests/setup.test.sh        exit 0 = pass
#
# NOTHING HERE TOUCHES THE REAL MACHINE, and that is the first thing to read rather than
# a footnote, because an unmodified `setup.sh` run against this machine would install
# Homebrew, install thirty-odd formulae and casks, clone and stow the dotfiles repo over
# $HOME, write macOS `defaults`, restart the Dock, and offer to chsh the login shell.
#
# That has already gone wrong in this project: a sibling script was sourced in order to
# reach one function and ran a full setup three times against the owner's machine,
# overwriting settings whose previous values are gone. So the containment is enforced
# here rather than remembered:
#
#   - `spawn` below is the ONLY place in this file that sources or executes setup.sh, and
#     it ALWAYS passes `--help`. That is not cosmetic. `main`'s first act with no
#     arguments is `ensure_homebrew`, which runs `/opt/homebrew/bin/brew` by ABSOLUTE
#     path — no PATH fence fences that — and then evals its `shellenv`, which prepends
#     the real brew's bin to PATH and unfences everything after it. `--help` is answered
#     inside `main`'s own argument loop, which exits before any step. It is therefore the
#     only argument under which even a setup.sh whose source guard has been deleted is
#     safe to source, which is exactly the mutation this file has to be able to run.
#     A corollary: the exit code of such a run is 0 whether or not `main` ran, so no
#     assertion here is anchored on an exit code.
#   - the environment starts from `/usr/bin/env -i`, so an ambient TARGET_DOTFILES or
#     ESETUP_SSH_IDENTITY cannot point a write back at the real tree even though HOME has
#     been redirected;
#   - HOME is a fresh directory under the per-run temp root, and `spawn` ABORTS THE WHOLE
#     SUITE — not the case — if it is ever this machine's own home or anything outside
#     that root. `home_is_safe` is the predicate, and it is asserted from both sides
#     below rather than trusted;
#   - PATH is REPLACED, never prepended, by a stub directory plus a fenced directory
#     holding one symlink per harmless utility these scripts use. The real brew, git,
#     curl, uv, defaults, sudo, chsh, killall, launchctl, bun and dotnet are unreachable
#     on any machine rather than only on one where they happen to be absent;
#   - setup.sh is NEVER run from this repo. Every run is a STAGED copy under the temp
#     root, built by ALLOWLIST (setup.sh plus modules/*.sh, with every script and the
#     identity binary replaced by recording stubs). A recursive copy of the checkout is
#     refused by construction, because the checkout holds scripts/db-tunnel.env and
#     symlinks into the private sibling repos;
#   - every spawn is under a watchdog, so a mutation that reintroduces a blocking read
#     fails instead of hanging a suite that has no timeout of its own.
#
# A terminal is allocated with script(1) rather than faked for the source-guard cases,
# because a guard that was never added must not be able to pass by hiding behind some
# other refusal that fires first on a closed stdin. The wrapper's own claim is asserted
# before anything rests on it.
#
# Portability: bash 3.2, the macOS system bash.
set -uo pipefail

HERE="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -P "$HERE/.." && pwd)"
REAL_HOME="$HOME"

[ -f "$ROOT/setup.sh" ] || { echo "cannot find setup.sh above the tests"; echo "0 passed, 1 failed"; exit 1; }
[ -d "$ROOT/modules" ] || { echo "cannot find modules/ above the tests"; echo "0 passed, 1 failed"; exit 1; }

T="$(cd -P "$(mktemp -d)" && pwd)"
trap 'rm -rf "$T"' EXIT
# The Linux form of script(1) takes one command string, so command lines are assembled by
# concatenation. Whitespace in the temp root would break that assembly in a way that reads
# as a test failure rather than as a harness failure.
case "$T" in *[[:space:]]*) echo "temp root contains whitespace: $T"; echo "0 passed, 1 failed"; exit 1 ;; esac

PASS=0; FAIL=0
pass() { PASS=$((PASS+1)); }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s\n    expected: %s\n    actual:   %s\n' "$1" "$2" "$3"; }
is()   { [ "$2" = "$3" ] && pass || bad "$1" "$2" "$3"; }
has()  { case "$2" in *"$3"*) pass ;; *) bad "$1" "contains $3" "$2" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1" "must not contain $3" "$2" ;; *) pass ;; esac; }

PROBE_LOG="$T/probe.log"; : > "$PROBE_LOG"
probe() { cat "$PROBE_LOG"; }

# --- the fence --------------------------------------------------------------
# One symlink per utility these scripts legitimately use. Everything else — every
# installer, every package manager, every macOS preference writer — is simply not on the
# PATH a run is given.
FENCE="$T/fence"; mkdir -p "$FENCE"
for u in awk basename cat chmod cp cut date dirname find grep head id ln ls mkdir mktemp \
         mv readlink rm rmdir sed sort tail touch tr uname wc sh bash; do
  p="$(command -v "$u" 2>/dev/null)" || continue
  case "$p" in /*) ln -sf "$p" "$FENCE/$u" ;; esac
done

# --- the stubs --------------------------------------------------------------
# Recording stubs for the dangerous tools. These never succeed: a module that reaches one
# of them gets a failure, and the attempt is on the probe log as evidence.
# A second set succeeds, for the pass that accepts every prompt: there the point is how far a
# Module gets, and a tool that fails ends it at its first line.
STUBS="$T/stubs"; STUBS_OK="$T/stubs-ok"; mkdir -p "$STUBS" "$STUBS_OK"
make_stub() { # $1 = directory, $2 = command name, $3 = exit code
  { printf '#!/bin/sh\n'
    printf 'printf "STUB %s %%s\\n" "$*" >> "${PROBE_LOG:-/dev/null}"\n' "$2"
    printf 'exit %s\n' "$3"
  } > "$1/$2"
  chmod +x "$1/$2"
}
DANGEROUS="brew git curl uv gh defaults sudo chsh killall launchctl open xcode-select
           xcodebuild dotnet fnm node yarn corepack bun fish rustup rustc rustup-init jq
           brctl stow rsync make cmake docker ssh scp pgrep systemsetup security"
for s in $DANGEROUS; do make_stub "$STUBS" "$s" 1; make_stub "$STUBS_OK" "$s" 0; done
# Deliberately NOT stubbed: agent-reach, claude, conda, sdk. Those are what
# the Steps produce, not what they run, and a `command -v` that finds one sends its Module
# down the "already present" branch. A machine with nothing on it is the state worth
# exercising, and the fence is what makes their absence true everywhere rather than only
# on a machine that happens not to have them.

# --- the stage --------------------------------------------------------------
# Allowlist, never a recursive copy. The scripts setup.sh and its modules invoke by path are
# stubs, because this file's seam is the module sourced with its helpers stubbed. (Of those
# scripts only install-vendor-skills.sh has a suite of its own.) The identity binary is a stub that SUCCEEDS, so the module's main
# path runs and records which path it resolved the binary from — that recorded path is
# what pins the variable under test to the script's own location.
stage() { # $1 = label; prints the staged directory
  local d="$T/stage-$1"
  mkdir -p "$d/modules" "$d/scripts" "$d/identity/bin"
  cp "$ROOT/setup.sh" "$d/setup.sh"
  cp "$ROOT"/modules/*.sh "$d/modules/"
  local s
  for s in clone-private-repos.sh install-claude-skills.sh install-job-skills.sh \
           install-vendor-skills.sh apply-toolchain-env.sh; do
    { printf '#!/bin/sh\n'
      printf 'printf "SCRIPT %s %%s\\n" "$*" >> "${PROBE_LOG:-/dev/null}"\n' "$s"
      printf 'exit 0\n'
    } > "$d/scripts/$s"
    chmod +x "$d/scripts/$s"
  done
  { printf '#!/bin/sh\n'
    printf 'printf "IDENTITY %%s %%s\\n" "$0" "$*" >> "${PROBE_LOG:-/dev/null}"\n'
    printf 'exit 0\n'
  } > "$d/identity/bin/identity"
  chmod +x "$d/identity/bin/identity"
  printf '%s\n' "$d"
}

# --- the refusals -----------------------------------------------------------
# Predicates rather than inline checks, so that the thing every other assertion in this
# file depends on can itself be asserted from both sides.
home_is_safe() { # 0 = safe to hand a run as its HOME
  [ -n "${1:-}" ] || return 1
  [ "$1" = "$REAL_HOME" ] && return 1
  case "$1" in "$T"/*) return 0 ;; esac
  return 1
}
stage_is_safe() { # 0 = safe to run setup.sh from
  [ -n "${1:-}" ] || return 1
  [ "$1" = "$ROOT" ] && return 1
  case "$1" in "$T"/*) return 0 ;; esac
  return 1
}

REFUSED="$T/harness-refused"

# spawn — the only place in this file that sources or executes setup.sh. Inputs:
#
#   SP_STAGE    staged copy to run (required)
#   SP_HOME     fake home (default: a fresh one under the temp root)
#   SP_CWD      working directory (default: a fresh empty one)
#   SP_TTY      1 = give the run a terminal (default 0)
#   SP_EXEC     1 = EXECUTE setup.sh; path = execute it by bare name, found on PATH;
#               otherwise SOURCE it
#   SP_SOURCE   shell to run after the source, in the same shell
#   SP_STUBS    stub directory (default: the one whose tools fail)
#
# Prints the run's combined output. No exit code is returned on purpose: `--help` makes
# every run here exit 0 whether or not main ran, so an exit-code assertion would pass for
# the very mutation this file exists to catch.
spawn() {
  local RUN; RUN=$(( $(cat "$T/run-counter") + 1 )); printf '%s' "$RUN" > "$T/run-counter"
  local stage="$SP_STAGE" home="${SP_HOME:-}" cwd="${SP_CWD:-}"
  local runner="$T/runner-$RUN.sh" outf="$T/out-$RUN"

  [ -n "$home" ] || { home="$T/home-$RUN"; mkdir -p "$home"; }
  [ -n "$cwd" ]  || { cwd="$T/cwd-$RUN";   mkdir -p "$cwd"; }

  # These abort the suite rather than failing a case: a spawn that could reach this
  # machine is not a failing test, it is a test that must not run. The exit below only
  # leaves the command substitution the caller reads this through, so the refusal is
  # also written to a file that `run_spawn` checks in the suite's own shell.
  if ! home_is_safe "$home"; then
    printf 'HARNESS REFUSED: unsafe fake home: %s\n' "$home" > "$REFUSED"; exit 1
  fi
  if ! stage_is_safe "$stage"; then
    printf 'HARNESS REFUSED: unsafe stage: %s\n' "$stage" > "$REFUSED"; exit 1
  fi

  {
    printf 'export HOME=%s\n' "$home"
    printf 'export PATH=%s\n' "${SP_STUBS:-$STUBS}:$FENCE"
    printf 'export PROBE_LOG=%s\n' "$PROBE_LOG"
    printf 'export TERM=dumb\n'
    # Belt and braces behind `env -i`: if the export above were ever written wrong, HOME
    # would be unset rather than real, and this refuses either way.
    printf 'case "${HOME:-}" in %s/*) : ;; *) echo RUNNER-REFUSED-HOME; exit 98 ;; esac\n' "$T"
    printf 'cd %s || exit 99\n' "$cwd"
    if [ "${SP_EXEC:-0}" = 1 ]; then
      printf 'exec /bin/bash %s/setup.sh --help\n' "$stage"
    elif [ "${SP_EXEC:-0}" = path ]; then
      printf 'PATH=%s:$PATH exec /bin/bash setup.sh --help\n' "$stage"
    else
      printf '. %s/setup.sh --help\n' "$stage"
      printf '%s\n' "${SP_SOURCE:-}"
    fi
  } > "$runner"

  kill_tree() { # <pid> — depth first, so no child is reparented and missed
    local p="$1" c
    for c in $(/usr/bin/pgrep -P "$p" 2>/dev/null); do kill_tree "$c"; done
    kill -9 "$p" 2>/dev/null
    return 0
  }

  local inner="/usr/bin/env -i /bin/bash $runner"
  local line="$inner"
  if [ "${SP_TTY:-0}" = 1 ]; then
    case "$(uname -s)" in
      Darwin) line="script -q /dev/null $inner" ;;
      *)      line="script -qec '$inner' /dev/null" ;;
    esac
  fi

  ( eval "$line" >"$outf" 2>&1 </dev/null ) & local pid=$!
  local waited=0
  while kill -0 "$pid" 2>/dev/null; do
    [ "$waited" -ge 20 ] && break
    sleep 1; waited=$((waited+1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    # The whole tree, not the subshell: script(1) is a grandchild holding the pty open,
    # and killing only its parent leaves it appending to the probe log the next case
    # reads.
    kill_tree "$pid"; wait "$pid" 2>/dev/null
    printf 'WATCHDOG: the spawn did not finish; something read from stdin\n' >> "$outf"
  else
    wait "$pid" 2>/dev/null
  fi
  # script(1) echoes the pty's own EOT and line discipline into its transcript.
  tr -d '\004\r' < "$outf"
}

printf '%s' 0 > "$T/run-counter"

# run_spawn — call spawn from the suite's own shell and leave the output in OUT. The
# refusal check belongs here rather than inside spawn: `OUT="$(spawn)"` is a command
# substitution, so an `exit` inside spawn ends that subshell and nothing else.
run_spawn() {
  OUT="$(spawn)"
  if [ -f "$REFUSED" ]; then
    cat "$REFUSED" >&2; echo "0 passed, 1 failed"; exit 1
  fi
}
reset_spawn() {
  SP_STAGE=""; SP_HOME=""; SP_CWD=""; SP_TTY=0; SP_EXEC=0; SP_SOURCE=""; SP_STUBS=""
  : > "$PROBE_LOG"
}

echo "setup.sh"

# ---------------------------------------------------------------------------
echo "== the fence and the harness, asserted rather than assumed =="
# If any of these is reachable through the fenced PATH alone, every case below is
# meaningless — and would pass.
for tool in brew git curl uv defaults sudo chsh killall launchctl bun dotnet rustup fish; do
  is "no $tool is reachable through the fence alone" "" \
     "$(PATH="$FENCE" /bin/bash -c "command -v $tool" 2>/dev/null)"
done
is "and the stub that answers for brew is the one under the temp root" "$STUBS/brew" \
   "$(PATH="$STUBS:$FENCE" /bin/bash -c 'command -v brew' 2>/dev/null)"

# The predicate every other case rests on, from both sides. One-sided, it could drift to
# "always refuse" (vacuously safe, and the suite would still be green) or to "always
# allow" (silently unsafe).
is "the fake-home refusal refuses this machine's own home"  "refused" "$(home_is_safe "$REAL_HOME" && echo allowed || echo refused)"
is "and refuses a home outside the temp root"               "refused" "$(home_is_safe /tmp/not-the-temp-root && echo allowed || echo refused)"
is "and refuses an empty home"                              "refused" "$(home_is_safe "" && echo allowed || echo refused)"
is "and allows a fresh home inside the temp root"           "allowed" "$(home_is_safe "$T/home-probe" && echo allowed || echo refused)"
is "the stage refusal refuses this very checkout"           "refused" "$(stage_is_safe "$ROOT" && echo allowed || echo refused)"
is "and allows a staged copy under the temp root"           "allowed" "$(stage_is_safe "$T/stage-probe" && echo allowed || echo refused)"

# The predicates above are worth nothing unless spawn consults them and the refusal
# reaches the suite's own shell rather than dying in the command substitution that reads
# spawn's output. Both halves of that wiring are tripped on purpose, in a subshell so the
# abort stays contained, and against paths that do not exist — so a wire that has come
# loose has nothing real to reach.
REFUSE_OUT="$( ( reset_spawn; SP_STAGE="$(stage refuse-home)"; SP_HOME=/nonexistent/home
                 run_spawn; echo SURVIVED-THE-REFUSAL ) 2>&1 )"
rm -f "$REFUSED"
has   "an unsafe fake home aborts the run"       "$REFUSE_OUT" "HARNESS REFUSED"
hasnt "and nothing after it runs"                "$REFUSE_OUT" "SURVIVED-THE-REFUSAL"
REFUSE_OUT="$( ( reset_spawn; SP_STAGE=/nonexistent/stage; SP_HOME="$T/home-refuse-stage"
                 mkdir -p "$SP_HOME"; run_spawn; echo SURVIVED-THE-REFUSAL ) 2>&1 )"
rm -f "$REFUSED"
has   "an unsafe stage aborts the run"           "$REFUSE_OUT" "HARNESS REFUSED"
hasnt "and nothing after that runs either"       "$REFUSE_OUT" "SURVIVED-THE-REFUSAL"

reset_spawn; SP_STAGE="$(stage tty)"; SP_TTY=1
SP_SOURCE='if [ -t 0 ]; then echo HARNESS-TTY-ON-STDIN; fi; if [ -t 1 ]; then echo HARNESS-TTY-ON-STDOUT; fi'
run_spawn
has "the wrapper really gives a run a terminal on stdin" "$OUT" "HARNESS-TTY-ON-STDIN"
has "and on stdout"                                      "$OUT" "HARNESS-TTY-ON-STDOUT"

reset_spawn; SP_STAGE="$(stage notty)"; SP_TTY=0
SP_SOURCE='if [ -t 0 ]; then echo HARNESS-TTY-ON-STDIN; else echo HARNESS-NO-TTY; fi'
run_spawn
has "and withholds one when asked to" "$OUT" "HARNESS-NO-TTY"

reset_spawn; SP_STAGE="$(stage setu)"
SP_SOURCE='case "$-" in *u*) echo HARNESS-SET-U-ON ;; *) echo HARNESS-SET-U-OFF ;; esac'
run_spawn
has "and a sourced run inherits the undefined-variable setting" "$OUT" "HARNESS-SET-U-ON"

# ---------------------------------------------------------------------------
echo "== sourcing setup.sh runs nothing, at a terminal =="
# The half of this that is not hypothetical. An agent sourced a sibling script in this
# project to reach one function and ran a full setup three times. At a terminal, because
# a guard that was never added must not be able to pass by hiding behind a refusal that
# fires first on a closed stdin.
reset_spawn; SP_STAGE="$(stage sourced)"; SP_TTY=1
SP_HOME="$T/home-sourced"; mkdir -p "$SP_HOME"
SP_SOURCE='if [ -t 0 ]; then echo GUARD-CASE-AT-A-TTY; fi
echo SOURCED-TO-THE-END; printf "ENTRY-POINT-IS=%s\n" "$(type -t setup_identity_routing)"'
HOME_BEFORE="$(cd "$SP_HOME" && find . | sort)"
run_spawn
hasnt "no step ran: the run never reached main" "$OUT" "Usage:"
has "and this case is the one that had a terminal" "$OUT" "GUARD-CASE-AT-A-TTY"
has "the file was read to its end"              "$OUT" "SOURCED-TO-THE-END"
is   "and sourcing is what it is for: the entry points are defined" "ENTRY-POINT-IS=function" \
     "$(printf '%s\n' "$OUT" | grep '^ENTRY-POINT-IS=')"
is   "nothing was attempted" "" "$(probe)"
is   "and nothing was written into the home it was given" "$HOME_BEFORE" "$(cd "$SP_HOME" && find . | sort)"

echo "== executing setup.sh directly still runs =="
# The other side of the guard. `--help` is answered inside main's argument loop, so this
# proves main was entered without letting it reach a step. The anchor is the output, not
# the exit code: a setup.sh that reaches no step at all also exits 0.
reset_spawn; SP_STAGE="$(stage executed)"; SP_TTY=1; SP_EXEC=1
SP_HOME="$T/home-executed"; mkdir -p "$SP_HOME"
HOME_BEFORE="$(cd "$SP_HOME" && find . | sort)"
run_spawn
has "main ran"                   "$OUT" "Usage:"
has "and answered for this repo" "$OUT" "--claude-skills"
is  "while attempting nothing"   "" "$(probe)"
is  "and writing nothing"        "$HOME_BEFORE" "$(cd "$SP_HOME" && find . | sort)"

# `bash setup.sh` from another directory, with the repo on PATH. Here $0 is the bare name and
# BASH_SOURCE[0] the full path, so a guard that compares the two does nothing and exits 0.
reset_spawn; SP_STAGE="$(stage on-path)"; SP_EXEC=path
run_spawn
has "main runs when bash finds setup.sh on PATH" "$OUT" "Usage:"

# --- the Module helper stubs ------------------------------------------------
# setup.sh's own shared machinery, replaced so that what runs when an entry point is
# called is the Module's own logic and nothing else. Every name here is one a Module's
# header comment already declares as a dependency.
cat > "$T/smoke-stubs.bash" <<'STUBS_EOF'
log_info()  { printf 'INFO %s\n' "$*"; }
log_warn()  { printf 'WARN %s\n' "$*"; }
log_error() { printf 'ERR %s\n' "$*"; }
record_manual() { printf 'MANUAL %s: %s\n' "$1" "$2"; }
record_failed() { printf 'FAILED %s: %s\n' "$1" "$2"; }
# Declining is the only safe answer, because accepting is what installs things.
prompt_yes_no() { printf 'PROMPT %s\n' "$1"; return 1; }
# A fresh machine owns nothing, which is also the branch that asks the most questions.
brew_owns_formula() { return 1; }
brew_owns_cask() { return 1; }
brew_install_formula() { printf 'BREW-FORMULA %s\n' "$1"; }
brew_install_cask() { printf 'BREW-CASK %s\n' "$1"; }
STUBS_EOF

# ---------------------------------------------------------------------------
echo "== the repo root comes from the script's own location =="
# The Modules are sourced into setup.sh's process and read its globals. Resolving it from the caller's working
# directory instead would be defeated by where a run was started — a `curl | bash`, a cron
# entry, a shell whose cwd is anywhere else.
reset_spawn; STG="$(stage root)"; SP_STAGE="$STG"
SP_CWD="$T/cwd-elsewhere"; mkdir -p "$SP_CWD"
SP_SOURCE='printf "MANAGER-REPO=[%s]\n" "$MANAGER_REPO"'
is "the run starts somewhere that is not the staged repo" "different" \
   "$([ "$SP_CWD" = "$STG" ] && echo same || echo different)"
run_spawn
is "the repo root is the directory setup.sh itself is in" "MANAGER-REPO=[${STG}]" \
   "$(printf '%s\n' "$OUT" | grep '^MANAGER-REPO=')"

echo "== the identity Module completes a run under the undefined-variable setting =="
# The defect this file was written for, reproduced at its seam. `setup_identity_routing ||
# true` is how setup.sh calls this, and under `set -u` the `|| true` does not save a run
# from an unassigned variable: bash aborts at the expansion. So the claim is not "the
# module returns 0", it is "the step after it is reached".
reset_spawn; STG="$(stage identity)"; SP_STAGE="$STG"
SP_SOURCE=". $T/smoke-stubs.bash
setup_identity_routing || true
echo REACHED-THE-NEXT-STEP"
run_spawn
hasnt "no expansion was refused"       "$OUT" "unbound variable"
has   "the next step is reached"       "$OUT" "REACHED-THE-NEXT-STEP"
has   "and the module resolved its binary under the staged repo, not elsewhere" \
      "$(probe)" "IDENTITY ${STG}/identity/bin/identity apply"

# --- the Module functions setup.sh calls --------------------------------------
# Written out, then checked against what is really there, so a Module function that setup.sh
# starts calling cannot quietly go uncovered. A function only another Module function calls is
# reached through its caller.
CALLED="disable_spotlight_hotkey install_claude install_macwhisper
optional_agent_reach optional_db_tunnel optional_dotnet optional_dotnet_versioned
optional_gcloud optional_karabiner_manager optional_miniconda
optional_obsidian_habit_tracker optional_obsidian_lingo optional_sdkman
run_fnm_default_node run_rustup_default_toolchain
set_fish_default_shell setup_claude_skills setup_dotfiles setup_identity_routing
speed_up_window_animations"

{ printf '%s\n' 'set +e'
  printf '%s\n' 'case "$-" in *u*) : ;; *) echo "SMOKE-ABORT: the undefined-variable setting is not in effect"; exit 1 ;; esac'
  printf '%s\n' 'for fn in \'
  printf '  %s \\\n' $CALLED
  printf '%s\n' '  ; do'
  printf '%s\n' '  if [ "$(type -t "$fn")" != function ]; then printf "NOT-A-FUNCTION %s\\n" "$fn"; continue; fi'
  # One subshell per call, so a refused expansion ends the call rather than the run and
  # every remaining function still gets its turn.
  printf '%s\n' '  smoke_out="$( ( "$fn" ) 2>&1 )"'
  printf '%s\n' '  printf "%s\\n" "$smoke_out"'
  printf '%s\n' '  case "$smoke_out" in'
  printf '%s\n' '    *"unbound variable"*) printf "REFUSED-EXPANSION %s\\n" "$fn" ;;'
  printf '%s\n' '    *"command not found"*) printf "MISSING-COMMAND %s\\n" "$fn" ;;'
  printf '%s\n' '    *) printf "COMPLETED %s\\n" "$fn" ;;'
  printf '%s\n' '  esac'
  printf '%s\n' 'done'
  printf '%s\n' 'echo SMOKE-REACHED-THE-END'
} > "$T/smoke-run.bash"

echo "== the list is the set that is there =="
# Comments are stripped first: a Module function named in one is not a call.
grep -v '^[[:space:]]*#' "$ROOT/setup.sh" > "$T/setup-code"
is "every Module function setup.sh calls is one this file calls" \
   "$(printf '%s\n' $CALLED | sort | tr '\n' ' ')" \
   "$(sed -n 's/^\([a-z_][a-z0-9_]*\)() {.*/\1/p' "$ROOT"/modules/*.sh | sort -u \
      | while read -r fn; do grep -qw -- "$fn" "$T/setup-code" && printf '%s\n' "$fn"; done | tr '\n' ' ')"
is "every Module on disk is one setup.sh sources" \
   "$(cd "$ROOT/modules" && ls *.sh | sort | tr '\n' ' ')" \
   "$(sed -n 's|^source "${MODULES_DIR}/\(.*\)"$|\1|p' "$ROOT/setup.sh" | sort | tr '\n' ' ')"
# The helpers are replaced by stubs, so a helper setup.sh renamed would still answer here and
# be missing on a machine.
for fn in $(sed -n 's/^\([a-z_]*\)() .*/\1/p' "$T/smoke-stubs.bash"); do
  is "setup.sh still defines $fn" "yes" "$(grep -q "^$fn()" "$ROOT/setup.sh" && echo yes || echo no)"
done

# ---------------------------------------------------------------------------
# Each of those functions, called once per pass with the helpers stubbed, under the setting
# that turned the original missing variable into an abort. `COMPLETED <name>` is withheld from
# a call that expanded an unassigned name or ran a command that is not there.
#
# Three passes: --upgrade, which converges and reports; interactive with every prompt
# declined; and interactive with every prompt accepted, which is the only one that reaches
# what a Module does after its question. Accepting is safe for the reason everything here is:
# HOME is fake and every installer is a stub. A line no pass reaches is still uncovered.
for smoke_pass in upgrade decline accept; do
  smoke_ni=0; smoke_stubs="$STUBS"; smoke_prompt=''
  case "$smoke_pass" in
    upgrade) smoke_ni=1; echo "== every Module function setup.sh calls, under --upgrade ==" ;;
    decline) echo "== the same, interactively, declining ==" ;;
    accept)  echo "== the same, interactively, accepting =="
             smoke_stubs="$STUBS_OK"
             smoke_prompt='prompt_yes_no() { printf "PROMPT %s\n" "$1"; return 0; }' ;;
  esac
  reset_spawn; STG="$(stage "smoke-$smoke_pass")"; SP_STAGE="$STG"; SP_STUBS="$smoke_stubs"
  # The submodules three of the Modules build from, as far as a Module looks before it builds.
  for sub in karabiner-manager obsidian-habit-tracker obsidian-lingo; do
    mkdir -p "$STG/$sub"; echo '{}' > "$STG/$sub/package.json"
  done
  SP_HOME="$T/home-smoke-$smoke_pass"; mkdir -p "$SP_HOME"
  SP_SOURCE=". $T/smoke-stubs.bash
$smoke_prompt
NONINTERACTIVE=$smoke_ni
. $T/smoke-run.bash"
  run_spawn
  hasnt "the undefined-variable setting was in effect" "$OUT" "SMOKE-ABORT"
  hasnt "no expansion was refused"                     "$OUT" "unbound variable"
  hasnt "no command was missing"                       "$OUT" "MISSING-COMMAND"
  has   "every function got its turn"                  "$OUT" "SMOKE-REACHED-THE-END"
  for fn in $CALLED; do
    has "$fn completed" "$OUT" "COMPLETED $fn"
  done
  # The Modules really ran. Only a Module body reaches any of these, so without them a loop
  # that called nothing at all would still report every COMPLETED above. `defaults` is the
  # stub: these two functions ask nothing, so every pass reaches them.
  has "the dotfiles step reached its clone"      "$(probe)" "STUB git clone"
  has "the identity step reached its binary"     "$(probe)" "IDENTITY ${STG}/identity/bin/identity apply"
  has "and the macOS steps reached defaults"     "$(probe)" "STUB defaults write com.apple.dock"
  # The writes that did happen landed in the home the run was given: absence of damage is not
  # evidence that HOME was honoured.
  is "the link the identity step makes landed in the fake home" "symlink" \
     "$([ -L "$SP_HOME/.local/bin/identity" ] && echo symlink || echo absent)"
  # What nobody agreed to was not attempted, and the three passes are three branches.
  case "$smoke_pass" in
    upgrade) hasnt "--upgrade asked nothing"                  "$OUT" "PROMPT" ;;
    decline) has   "the declining pass asked"                 "$OUT" "PROMPT" ;;
    accept)  has   "the accepting pass got past a question"   "$(probe)" "STUB chsh -s"
             has   "and into a build"                         "$(probe)" "STUB yarn build" ;;
  esac
  if [ "$smoke_pass" != accept ]; then
    hasnt "no package manager was reached"     "$(probe)" "STUB brew install"
    hasnt "nothing asked for root"             "$(probe)" "STUB sudo"
    hasnt "and the login shell was left alone" "$(probe)" "STUB chsh"
  fi
done

# ---------------------------------------------------------------------------
echo "== a step that fails is reported, and does not end the run =="
# Under the script's own `set -e`, which the passes above switch off.
reset_spawn; SP_STAGE="$(stage failing)"
SP_SOURCE=". $T/smoke-stubs.bash
rust_present() { return 0; }
speed_up_window_animations
upgrade_rust
echo REACHED-THE-NEXT-STEP"
run_spawn
has "a refused defaults write does not abort"         "$OUT" "REACHED-THE-NEXT-STEP"
has "and a failed rustup check is a failure"          "$OUT" "FAILED rust: rustup check exited 1"
hasnt "never 'up to date'"                            "$OUT" "toolchain up to date"

echo "== MacWhisper: installed by the run, licensed by a person =="
# The stubbed `security` fails in one set and succeeds in the other, which is a Mac without
# a licence and a Mac with one.
MW_OWNED='brew_owns_cask() { [ "$1" = macwhisper ]; }'
reset_spawn; SP_STAGE="$(stage mw-unlicensed)"
SP_SOURCE=". $T/smoke-stubs.bash
$MW_OWNED
install_macwhisper"
run_spawn
has   "the cask goes through the shared cask step"  "$OUT" "BREW-CASK macwhisper"
has   "a Mac with no licence is told to enter one"  "$OUT" "MANUAL macwhisper: no Pro licence"
hasnt "the lookup never asks for the key itself"    "$(probe)" " -w"
reset_spawn; SP_STAGE="$(stage mw-licensed)"; SP_STUBS="$STUBS_OK"
SP_SOURCE=". $T/smoke-stubs.bash
$MW_OWNED
install_macwhisper"
run_spawn
hasnt "a licensed Mac is told nothing"              "$OUT" "MANUAL macwhisper"
reset_spawn; SP_STAGE="$(stage mw-absent)"
SP_SOURCE=". $T/smoke-stubs.bash
install_macwhisper"
run_spawn
hasnt "a cask that did not land asks for no licence" "$OUT" "MANUAL macwhisper"

echo "== the fish completion lines survive a config that already has an end =="
reset_spawn; SP_STAGE="$(stage fish)"; SP_HOME="$T/home-fish"
FISH_CFG="$SP_HOME/kernvex/dotfiles/fish/.config/fish/config.fish"
mkdir -p "$(dirname "$FISH_CFG")"; printf 'if true\nend\n' > "$FISH_CFG"
SP_SOURCE='CAVEATS_ACTION=("fish completions are in vendor_completions.d")
apply_known_caveat_actions; apply_known_caveat_actions'
run_spawn
is "both directories are added, once each" "2" "$(grep -c 'set -p fish_complete_path' "$FISH_CFG")"
is "and every if still has its end" "$(grep -c '^if ' "$FISH_CFG")" "$(grep -c '^end$' "$FISH_CFG")"

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
