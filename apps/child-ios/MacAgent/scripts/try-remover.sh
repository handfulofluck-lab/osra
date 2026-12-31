#!/usr/bin/env bash
#
# Installs OSRA on a throwaway CI Mac and removes it again (#628). It needs `sudo`, changes the Mac it runs on, and
# refuses to run anywhere but on GitHub's own machines.
#
# The app is unsigned here, so macOS refuses to remove a web filter for it. That is the first row: nothing may
# change then. For the second row a stand-in answers for the app that macOS did it. The real answer is a row on
# the test Mac.
#
# Usage: try-remover.sh <OSRA-….pkg> <OSRA-remove-….pkg> [<folder for pictures of the window about an SOS>]
set -euo pipefail

[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] \
  || { echo "only for GitHub's own machines" >&2; exit 2; }
INSTALLER="${1:?}"
REMOVER="${2:?}"
PICTURES="${3:-}"
LABEL="com.osratech.agent"
HOST="/Applications/OSRAMacHost.app/Contents/MacOS/OSRAMacHost"
KEYCHAIN="/Library/Keychains/System.keychain"
PLACES=("/Applications/OSRAMacHost.app" "/Library/PrivilegedHelperTools/$LABEL" "/Library/LaunchDaemons/$LABEL.plist"
  "/Library/LaunchAgents/$LABEL.menu.plist" "/Library/Application Support/OSRA")

fail() { echo "try-remover: $1" >&2; sudo tail -40 /var/log/install.log >&2; exit 1; }
runs() { sudo launchctl print "system/$LABEL" >/dev/null 2>&1; }

sudo installer -pkg "$INSTALLER" -target / || fail "it could not be installed"
runs || fail "the daemon does not run after the install"
sudo mkdir -p "/Library/Application Support/OSRA"
sudo touch "/Library/Application Support/OSRA/app-usage.json"
sudo security add-generic-password -A -s "$LABEL" -a agent.deviceToken -w not-a-secret "$KEYCHAIN"

if sudo installer -pkg "$REMOVER" -target /; then fail "it reports success although the web filter stayed"; fi
runs || fail "the daemon was stopped although the web filter stayed"
for place in "${PLACES[@]}"; do sudo test -e "$place" || fail "$place is gone although the web filter stayed"; done

# An SOS that waits, on a Mac that can't send it. The person at the screen must read that; here a click is missing, so
# the window is closed as soon as it is seen.
rm -f /tmp/osra-sos-window
printf '[{"key":"try","user":501,"childId":"c","deviceId":"d","pressedAt":%s,"stage":"waiting","attempts":1}]' \
  "$(($(date +%s) - 978307200))" | sudo tee "/Library/Application Support/OSRA/sos-pending.json" >/dev/null
(
  for _ in $(seq 120); do
    if pgrep -fl 'with icon caution giving up' > /tmp/osra-sos-window; then sleep 2; sudo pkill -x osascript; exit 0; fi
    sleep 1
  done
) &

printf '#!/bin/bash\necho "$1" >> /tmp/osra-host-asked\n' | sudo tee "$HOST" >/dev/null
sudo installer -pkg "$REMOVER" -target / || fail "it could not be removed"
grep -q "SOS was pressed on this computer" /tmp/osra-sos-window || fail "nobody was told about the SOS that was not sent"
grep -qx deactivate /tmp/osra-host-asked || fail "the web filter was not removed"
if runs; then fail "the daemon still runs"; fi
for place in "${PLACES[@]}"; do if sudo test -e "$place"; then fail "$place is still there"; fi; done
if pkgutil --pkg-info "$LABEL.pkg" >/dev/null 2>&1; then fail "the Mac still lists OSRA as installed"; fi
if sudo security find-generic-password -s "$LABEL" "$KEYCHAIN" >/dev/null 2>&1; then fail "a key was left behind"; fi

# A second time there is nothing left to remove, and that is no fault.
sudo installer -pkg "$REMOVER" -target / || fail "removing it twice fails"

# How that window looks in each language, for the Bureaus.
if [[ -n "$PICTURES" ]]; then
  mkdir -p "$PICTURES"
  words="installer/remover/scripts/sos-not-sent"
  for text in "$words"/*.txt; do
    { IFS= read -r title; IFS= read -r sentence; IFS= read -r button; } < "$text"
    osascript -e "$(cat "$words/window.applescript")" "$title" "$sentence" "$button" >/dev/null 2>&1 &
    sleep 3
    screencapture -x "$PICTURES/sos-not-sent-$(basename "$text" .txt).png" || fail "no picture of the window"
    pkill -x osascript || fail "the window did not stay open: $text"
    wait || true
  done
fi
echo "try-remover: ok"
