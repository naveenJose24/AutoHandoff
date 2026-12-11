#!/bin/zsh
# Builds AutoHandoff and (with "install") sets it to start at login.
set -e
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
cd "$(dirname "$0")"

xcrun swiftc -O main.swift menubar.swift -o AutoHandoff \
  -framework CoreAudio -framework AudioToolbox -framework IOBluetooth \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
codesign -s - -f -i local.autohandoff AutoHandoff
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
