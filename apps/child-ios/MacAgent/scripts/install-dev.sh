#!/bin/bash
# Mac step (ii), #775: builds the daemon and installs it as a launch daemon ON A TEST MAC. This is the test
# bed's installer, not the product's: the notarised installer is ADR-0036 build step (vi).
#
# Run as an administrator, from apps/child-ios/MacAgent:   sudo ./scripts/install-dev.sh
# It builds as the user who called sudo (never as root), then copies three files:
#   /Library/PrivilegedHelperTools/com.osratech.agent     root:wheel 0755
#   /Library/LaunchDaemons/com.osratech.agent.plist       root:wheel 0644
#   /Library/LaunchAgents/com.osratech.agent.menu.plist   root:wheel 0644, only with OSRAMacHost.app in /Applications
# and starts the job. A rebuilt binary is a different program to the System keychain, so an existing pairing
# is cleared first; pair again afterwards with:  sudo /Library/PrivilegedHelperTools/com.osratech.agent pair
#
# Planted fault for #775's "wrong HMAC key" row:   sudo ./scripts/install-dev.sh --plant-wrong-hmac-key
# That build signs its secret proof with a wrong key, says so in `version` and in the log, and must never pair:
# `pair` with a real code and the parent's Allow has to end in "error: secret_refused invalid_signature" and
# `status` in "not_paired". Install again without the flag afterwards.
set -euo pipefail

PLANT=()
case "${1:-}" in
  "") ;;
  --plant-wrong-hmac-key) PLANT=(-Xswiftc -DOSRA_PLANT_WRONG_HMAC_KEY) ;;
  *) echo "usage: sudo ./scripts/install-dev.sh [--plant-wrong-hmac-key]" >&2; exit 64 ;;
esac

if [ "$(id -u)" -ne 0 ]; then echo "run with sudo" >&2; exit 77; fi
if [ -z "${SUDO_USER:-}" ] || [ "$SUDO_USER" = "root" ]; then echo "run with sudo from an administrator account, not as root" >&2; exit 64; fi

HERE="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="com.osratech.agent"
BINARY="/Library/PrivilegedHelperTools/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
MENU="$LABEL.menu"
MENU_PLIST="/Library/LaunchAgents/$MENU.plist"

# ${PLANT[@]+...}: an empty array is "unbound" to bash 3.2 (macOS's /bin/bash) under `set -u`.
sudo -u "$SUDO_USER" swift build -c release --package-path "$HERE" ${PLANT[@]+"${PLANT[@]}"}
BUILT="$(sudo -u "$SUDO_USER" swift build -c release --package-path "$HERE" --show-bin-path)/osra-agent"
plutil -lint "$HERE/launchd/$LABEL.plist" "$HERE/launchd/$MENU.plist"

if launchctl print "system/$LABEL" >/dev/null 2>&1; then launchctl bootout "system/$LABEL" || true; fi
if [ -x "$BINARY" ]; then "$BINARY" unpair || true; fi

install -d -o root -g wheel -m 0755 /Library/PrivilegedHelperTools
install -o root -g wheel -m 0755 "$BUILT" "$BINARY"
install -o root -g wheel -m 0644 "$HERE/launchd/$LABEL.plist" "$PLIST"
launchctl bootstrap system "$PLIST"
# The OSRA menu: every account gets it at its next login, the account on the screen gets it now.
if [ -d /Applications/OSRAMacHost.app ]; then
  install -o root -g wheel -m 0644 "$HERE/launchd/$MENU.plist" "$MENU_PLIST"
  SCREEN_USER="$(stat -f %u /dev/console)"
  launchctl bootout "gui/$SCREEN_USER/$MENU" 2>/dev/null || true
  launchctl bootstrap "gui/$SCREEN_USER" "$MENU_PLIST" || echo "menu: starts at the next login"
else
  echo "menu: not installed, no OSRAMacHost.app in /Applications"
fi
launchctl print "system/$LABEL" | grep -E "state =|pid =" || true
echo "installed: $("$BINARY" version)"
