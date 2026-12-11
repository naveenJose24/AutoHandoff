#!/bin/zsh
# Builds AutoHandoff and (with "install") sets it to start at login.
set -e
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
cd "$(dirname "$0")"

xcrun swiftc -O main.swift menubar.swift control.swift -o AutoHandoff \
  -framework CoreAudio -framework AudioToolbox -framework IOBluetooth \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
# Sign away from Info.plist: next to it, codesign treats the folder as a bundle and the
# lone copied binary then fails signature validation. The usage strings are already inside
# the Mach-O (__info_plist section), so an isolated ad-hoc signature is self-contained.
_t=$(mktemp -d); cp AutoHandoff "$_t/AutoHandoff"
codesign -s - -f -i local.autohandoff "$_t/AutoHandoff"
mv "$_t/AutoHandoff" AutoHandoff; rmdir "$_t"
echo "Built ./AutoHandoff"

if [[ "$1" == "install" ]]; then
  mkdir -p ~/Applications ~/Library/LaunchAgents
  launchctl bootout gui/$(id -u)/local.autohandoff 2>/dev/null || true
  rm -f ~/Applications/AutoHandoff   # new file, not overwrite: macOS kills overwritten signed binaries
  cp AutoHandoff ~/Applications/AutoHandoff
  sed "s|__BIN__|$HOME/Applications/AutoHandoff|; s|__LOG__|$HOME/Library/Logs/AutoHandoff.log|" \
    local.autohandoff.plist > ~/Library/LaunchAgents/local.autohandoff.plist
  launchctl bootout gui/$(id -u)/local.autohandoff 2>/dev/null || true
  launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.autohandoff.plist
  echo "Installed. Log: ~/Library/Logs/AutoHandoff.log"
fi

if [[ "$1" == "uninstall" ]]; then
  launchctl bootout gui/$(id -u)/local.autohandoff 2>/dev/null || true
  rm -f ~/Library/LaunchAgents/local.autohandoff.plist ~/Applications/AutoHandoff
  echo "Removed."
fi
