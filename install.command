#!/bin/zsh
# AutoHandoff installer — double-click, or run: ./install.command   (uninstall: ./install.command uninstall)
set -e
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
cd "$(dirname "$0")"
LABEL=local.autohandoff
AGENT=~/Library/LaunchAgents/$LABEL.plist

launchctl bootout gui/$(id -u)/$LABEL 2>/dev/null || true

if [[ "$1" == "uninstall" ]]; then
  rm -f "$AGENT" ~/Applications/AutoHandoff
  echo "AutoHandoff removed."; exit 0
fi

ver=$(sw_vers -productVersion)
if [[ "$(printf '%s\n14.2\n' "$ver" | sort -V | head -1)" != "14.2" ]]; then
  echo "Needs macOS 14.2 or newer (this Mac: $ver)."; exit 1
fi

NAME=${1:-WH-1000XM4}
IDLE=${2:-1.5}

mkdir -p ~/Applications ~/Library/LaunchAgents ~/Library/Logs
cp AutoHandoff ~/Applications/AutoHandoff
xattr -dr com.apple.quarantine ~/Applications/AutoHandoff 2>/dev/null || true
chmod +x ~/Applications/AutoHandoff

sed -e "s|__BIN__|$HOME/Applications/AutoHandoff|" \
    -e "s|__LOG__|$HOME/Library/Logs/AutoHandoff.log|" \
    -e "s|<string>WH-1000XM4</string>|<string>$NAME</string>|" \
    -e "s|<key>AH_IDLE</key><string>[^<]*</string>|<key>AH_IDLE</key><string>$IDLE</string>|" \
    local.autohandoff.plist > "$AGENT"
launchctl bootstrap gui/$(id -u) "$AGENT"

echo "AutoHandoff installed for '$NAME' (release after ${IDLE}s)."
echo "Allow the Bluetooth and System Audio Recording pop-ups."
echo "Log: tail -f ~/Library/Logs/AutoHandoff.log"
