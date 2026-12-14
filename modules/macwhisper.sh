# Module: macwhisper — sourced by setup.sh, not executable on its own.
# Depends on shared machinery in setup.sh: log_info, record_manual, brew_install_cask, brew_owns_cask.

# MacWhisper Pro: transcription, speaker labels and dictation, all on this Mac. The cask
# also links `mw`, the command-line tool the /watch skill transcribes with, so do not use
# the app's own Settings > Advanced > Command-Line Tool installer: it puts a second copy in
# /usr/local/bin. Nothing is asserted in the dotfiles repo: speaker detection is on out of
# the box, and the model choice only means something once the app has downloaded that model.
install_macwhisper() {
  brew_install_cask macwhisper "MacWhisper"
  brew_owns_cask macwhisper || return 0

  # The app documents no unattended activation, and this repo is public, so the key is entered
  # by hand and lives in the login Keychain. This looks only at whether the entry exists;
  # never add -w, which prints the key.
  if security find-generic-password -s com.goodsnooze.MacWhisper -a gumroadLicenseKey_Key &>/dev/null; then
    log_info "MacWhisper: Pro licence present in the Keychain."
  else
    record_manual "macwhisper" "no Pro licence on this Mac — open MacWhisper and enter the key from https://gumroad.com/library (one licence covers about 3 Macs; free a seat with Settings > Pro > Remove License)"
  fi
}
