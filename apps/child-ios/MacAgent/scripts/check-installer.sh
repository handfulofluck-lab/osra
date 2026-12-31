#!/usr/bin/env bash
#
# Check what is inside the installer package, signed or unsigned (#628). Each check is a mistake that builds
# cleanly and shows only on a family's Mac. Nothing is installed.
#
# Usage: check-installer.sh <OSRA-….pkg> <staging|production>
set -euo pipefail

cd "$(dirname "$0")/.."

PACKAGE="${1:?usage: check-installer.sh <package> <staging|production>}"
SERVER="${2:?usage: check-installer.sh <package> <staging|production>}"
LABEL="com.osratech.agent"
case "$SERVER" in
  staging) SERVER_HOST="api.staging.osratech.com" ;;
  production) SERVER_HOST="api.osratech.com" ;;
  *) echo "the server is staging or production" >&2; exit 2 ;;
esac

fail() { echo "installer: $1" >&2; exit 1; }
value() { /usr/libexec/PlistBuddy -c "Print $2" "$1" 2>/dev/null || true; }
same() { [[ "$2" == "$3" ]] || fail "$1 is '$2', expected '$3'"; }

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
pkgutil --expand-full "$PACKAGE" "$SCRATCH/package"
PART="$SCRATCH/package/OSRA-component.pkg"
FILES="$PART/Payload"
APP="$FILES/Applications/OSRAMacHost.app"
DAEMON="$FILES/Library/PrivilegedHelperTools/$LABEL"

# Exactly four things, each where launchd and the system look for it.
(cd "$FILES" && find . -type f -o -type l) | grep -v '^\./Applications/OSRAMacHost\.app/' | sort > "$SCRATCH/found"
printf '%s\n' "./Library/LaunchAgents/$LABEL.menu.plist" "./Library/LaunchDaemons/$LABEL.plist" \
  "./Library/PrivilegedHelperTools/$LABEL" | sort > "$SCRATCH/expected"
diff "$SCRATCH/expected" "$SCRATCH/found" >&2 || fail "the package installs other files than expected"
[[ -d "$APP/Contents/Library/SystemExtensions/$LABEL.filter.systemextension" ]] || fail "the app has no web filter"

# Everything belongs to root, and only root can change it: a child who could swap a file would own the Mac.
lsbom -p MUGf "$PART/Bom" > "$SCRATCH/bom"
awk -F'\t' '
  $4 == "." || $4 == "./Applications" || $4 == "./Library" { next }
  $2 != "root" || substr($1, 6, 1) == "w" || substr($1, 9, 1) == "w" { print; bad = 1 }
  END { exit bad }' "$SCRATCH/bom" >&2 || fail "a file is not root's alone"

# macOS starts the menu in the child's account, so everybody must be able to read each file and to start each program.
awk -F'\t' '
  { kind = substr($1, 1, 1); start = substr($1, 10, 1) }
  kind == "l" { next }
  substr($1, 8, 1) != "r" || (substr($1, 4, 1) == "x" && start != "x" && start != "t") { print; bad = 1 }
  END { exit bad }' "$SCRATCH/bom" >&2 || fail "a child's account can't read or start a file"

# Another copy of the app on the Mac must not be updated in place of this one.
awk '/<relocate>/ { inside = 1 } inside && /<bundle / { bad = 1 } /<\/relocate>/ { inside = 0 } END { exit bad }' \
  "$PART/PackageInfo" || fail "the Installer may put the app somewhere else"

[[ -x "$PART/Scripts/postinstall" ]] || fail "nothing starts the daemon after the install"
for job in "Library/LaunchDaemons/$LABEL.plist" "Library/LaunchAgents/$LABEL.menu.plist"; do
  program="$(value "$FILES/$job" :ProgramArguments:0)"
  [[ -n "$program" && -x "$FILES$program" ]] || fail "$job starts '$program', which the package does not install"
done

for binary in "$DAEMON" "$APP/Contents/MacOS/OSRAMacHost" \
  "$APP/Contents/Library/SystemExtensions/$LABEL.filter.systemextension/Contents/MacOS/$LABEL.filter"; do
  lipo "$binary" -verify_arch arm64 x86_64 || fail "$(basename "$binary") does not run on every Mac"
done

"$DAEMON" version > "$SCRATCH/version"
same "the daemon's server" "$(sed -n 's/^server: //p' "$SCRATCH/version")" "$SERVER_HOST"
if grep -q "PLANTED" "$SCRATCH/version"; then fail "the daemon carries a planted fault"; fi
INFO="$APP/Contents/Info.plist"
VERSION="$(value "$INFO" :CFBundleShortVersionString)+$(value "$INFO" :CFBundleVersion)"
same "the daemon's version" "$(sed -n 's|^agent-macos/\([^ ]*\) .*|\1|p' "$SCRATCH/version")" "$VERSION"
FILTER_INFO="$APP/Contents/Library/SystemExtensions/$LABEL.filter.systemextension/Contents/Info.plist"
same "the web filter's version" \
  "$(value "$FILTER_INFO" :CFBundleShortVersionString)+$(value "$FILTER_INFO" :CFBundleVersion)" "$VERSION"

echo "installer: ok ($VERSION, $SERVER_HOST)"
