#!/usr/bin/env bash
#
# Check the shape of a built host app and the system extension inside it (#988). Works on signed and unsigned
# builds; CI runs it on the unsigned one. Each check is a mistake that builds cleanly and then fails only on a
# signed Mac, with a message that points somewhere else.
#
# Usage: check-filter-bundle.sh <OSRAMacHost.app> [<team prefix, "TEAMID.">]
set -euo pipefail

APP="${1:?usage: check-filter-bundle.sh <OSRAMacHost.app> [<team prefix>]}"
PREFIX="${2:-}"
ID="com.osratech.agent.filter"
PROVIDER="OSRAMacAgentFilterProvider.FilterDataProvider"
# How Swift registers that class with the Objective-C runtime, which is where the system looks it up.
PROVIDER_SYMBOL="_TtC26OSRAMacAgentFilterProvider18FilterDataProvider"

fail() { echo "filter bundle: $1" >&2; exit 1; }
value() { /usr/libexec/PlistBuddy -c "Print $2" "$1" 2>/dev/null || true; }
same() { [[ "$2" == "$3" ]] || fail "$1 is '$2', expected '$3'"; }

EXT="$APP/Contents/Library/SystemExtensions/$ID.systemextension"
[[ -d "$EXT" ]] || fail "no $ID.systemextension in the app's Contents/Library/SystemExtensions"

INFO="$EXT/Contents/Info.plist"
same "extension identifier" "$(value "$INFO" :CFBundleIdentifier)" "$ID"
same "extension package type" "$(value "$INFO" :CFBundlePackageType)" "SYSX"
same "provider class" "$(value "$INFO" :NetworkExtension:NEProviderClasses:com.apple.networkextension.filter-data)" "$PROVIDER"
same "NEMachServiceName" "$(value "$INFO" :NetworkExtension:NEMachServiceName)" "$PREFIX$ID"
same "host identifier" "$(value "$APP/Contents/Info.plist" :CFBundleIdentifier)" "com.osratech.agent.host"

# The menu's words (#2032). Without them the app builds, and the child sees an empty menu.
TEXT="$APP/Contents/Resources/OSRAMacAgent_OSRAMacMenu.bundle"
for language in en ar fr id ms tr ur; do
  [[ -n "$(find "$TEXT" -path "*/$language.lproj/Localizable.strings" 2>/dev/null)" ]] \
    || fail "the menu has no $language text in the app"
done

EXECUTABLE="$EXT/Contents/MacOS/$(value "$INFO" :CFBundleExecutable)"
[[ -f "$EXECUTABLE" ]] || fail "the extension has no executable"

# Into files, not pipes: `grep -q` closes a pipe early, which `pipefail` would report as a failure.
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
strings -a "$EXECUTABLE" > "$SCRATCH/strings"
grep -q "$PROVIDER_SYMBOL" "$SCRATCH/strings" || fail "the provider class is not inside the extension's executable"
otool -L "$EXECUTABLE" > "$SCRATCH/libraries"
if grep '@rpath' "$SCRATCH/libraries" | grep -v 'libswift' >&2; then
  fail "the extension needs a library that is not in the bundle"
fi

echo "filter bundle: ok"
