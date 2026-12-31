#!/usr/bin/env bash
#
# Build the Mac installer package (ADR-0036 build step (vi), #628): the app with the web filter, the daemon and
# both launchd jobs in one .pkg. Next to it stands a second, small package that takes OSRA off a Mac again.
#
# For families, on a Mac with the signing identities:
#   SERVER=production \
#   CODESIGN_IDENTITY="Developer ID Application: <name> (TEAMID)" \
#   INSTALLER_IDENTITY="Developer ID Installer: <name> (TEAMID)" \
#   HOST_PROFILE=... FILTER_PROFILE=... \
#   NOTARY_PROFILE=<name given to `xcrun notarytool store-credentials`> \
#   ./scripts/build-installer.sh
#
# In CI, unsigned, around an app that is already built:
#   SERVER=staging UNSIGNED_APP=/path/to/OSRAMacHost.app ./scripts/build-installer.sh
#
# No identity, team id, profile or password is written to the repository or read from the command line.
set -euo pipefail

cd "$(dirname "$0")/.."

LABEL="com.osratech.agent"
OUT="${INSTALLER_OUT_DIR:-.build/installer}"
UNSIGNED_APP="${UNSIGNED_APP:-}"

# No default: a build for the wrong server looks the same until someone pairs.
case "${SERVER:-}" in
  staging) DEFINE=() ;;
  production) DEFINE=(-Xswiftc -DOSRA_PRODUCTION_SERVER) ;;
  *) echo "SERVER must be staging or production" >&2; exit 2 ;;
esac

if [[ -z "$UNSIGNED_APP" ]]; then
  # Everything is asked for before the long build starts.
  for name in CODESIGN_IDENTITY INSTALLER_IDENTITY HOST_PROFILE FILTER_PROFILE NOTARY_PROFILE; do
    [[ -n "${!name:-}" ]] || { echo "$name is required (or UNSIGNED_APP for an unsigned package)" >&2; exit 2; }
  done
fi

rm -rf "$OUT"
mkdir -p "$OUT"

# One binary for Apple silicon and Intel: macOS 14 to 26 run on both.
# ${DEFINE[@]+...}: an empty array is "unbound" to bash 3.2 (macOS's /bin/bash) under `set -u`.
build() { # <arch> [<more options>]
  local arch="$1"; shift
  swift build -c release --product osra-agent --arch "$arch" --scratch-path ".build/installer-$SERVER-$arch" \
    ${DEFINE[@]+"${DEFINE[@]}"} "$@"
}
DAEMON="$OUT/$LABEL"
for arch in arm64 x86_64; do
  build "$arch"
  cp "$(build "$arch" --show-bin-path)/osra-agent" "$DAEMON.$arch"
done
lipo -create -output "$DAEMON" "$DAEMON.arm64" "$DAEMON.x86_64"

if [[ -n "$UNSIGNED_APP" ]]; then
  APP="$UNSIGNED_APP"
  # lipo drops the linker's signature, and Apple silicon runs nothing that has none. This one names nobody.
  codesign --force --identifier "$LABEL" --sign - "$DAEMON"
else
  OUT_DIR=".build/xcode" ./scripts/build-filter-extension.sh
  APP=".build/xcode/Build/Products/Release/OSRAMacHost.app"
  # The System keychain trusts the program that stored the pairing. The same identifier and team in every version
  # make an update the same program to it.
  codesign --force --timestamp --options runtime --identifier "$LABEL" --sign "$CODESIGN_IDENTITY" "$DAEMON"
  codesign --verify --strict --verbose=2 "$DAEMON"
  team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
  [[ "$(team "$DAEMON")" == "$(team "$APP")" ]] || { echo "the app and the daemon are signed by two teams" >&2; exit 1; }
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"

ROOT="$OUT/root"
mkdir -p "$ROOT/Applications" "$ROOT/Library/PrivilegedHelperTools" "$ROOT/Library/LaunchDaemons" \
  "$ROOT/Library/LaunchAgents"
ditto "$APP" "$ROOT/Applications/OSRAMacHost.app"
install -m 0755 "$DAEMON" "$ROOT/Library/PrivilegedHelperTools/$LABEL"
install -m 0644 "launchd/$LABEL.plist" "$ROOT/Library/LaunchDaemons/$LABEL.plist"
install -m 0644 "launchd/$LABEL.menu.plist" "$ROOT/Library/LaunchAgents/$LABEL.menu.plist"
# These folders are macOS's own. The package names them with the modes they already have.
chmod 0775 "$ROOT/Applications"
chmod 1755 "$ROOT/Library/PrivilegedHelperTools"
chmod 0755 "$ROOT" "$ROOT/Library" "$ROOT/Library/LaunchDaemons" "$ROOT/Library/LaunchAgents"
# The child's account must be able to read and start the app, whatever the building Mac allows others by default.
chmod -R a+rX,go-w "$ROOT/Applications/OSRAMacHost.app"

# By default the Installer updates a copy of the app wherever it finds one, and leaves a newer app alone. Both
# would separate the app from its daemon.
pkgbuild --analyze --root "$ROOT" "$OUT/components.plist"
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsRelocatable false' -c 'Set :0:BundleIsVersionChecked false' \
  "$OUT/components.plist"

pkgbuild --root "$ROOT" --component-plist "$OUT/components.plist" --identifier "$LABEL.pkg" \
  --version "$VERSION.$BUILD" --scripts installer/scripts --install-location / --ownership recommended \
  "$OUT/OSRA-component.pkg"
sed "s/@VERSION@/$VERSION.$BUILD/" installer/distribution.xml > "$OUT/distribution.xml"

# The file says what it is: only a signed package for the live server has the plain name.
NAME="OSRA-$VERSION-$BUILD"
[[ "$SERVER" == production ]] || NAME="$NAME-$SERVER"
[[ -z "$UNSIGNED_APP" ]] || NAME="$NAME-unsigned"
PACKAGE="$OUT/$NAME.pkg"

# The remover knows no server and works for every version. It installs nothing: its script does the work.
REMOVER="$OUT/OSRA-remove-$VERSION-$BUILD.pkg"
[[ -z "$UNSIGNED_APP" ]] || REMOVER="${REMOVER%.pkg}-unsigned.pkg"
pkgbuild --nopayload --identifier "$LABEL.remove.pkg" --version "$VERSION.$BUILD" \
  --scripts installer/remover/scripts "$OUT/OSRA-remove-component.pkg"
sed "s/@VERSION@/$VERSION.$BUILD/" installer/remover/distribution.xml > "$OUT/distribution-remove.xml"

wrap() { # <distribution> <package> [<more options>]
  local distribution="$1" package="$2"; shift 2
  if [[ -n "$UNSIGNED_APP" ]]; then
    productbuild --distribution "$distribution" --package-path "$OUT" "$@" "$package"
  else
    productbuild --distribution "$distribution" --package-path "$OUT" "$@" \
      --sign "$INSTALLER_IDENTITY" --timestamp "$package"
  fi
}
wrap "$OUT/distribution.xml" "$PACKAGE"
wrap "$OUT/distribution-remove.xml" "$REMOVER" --resources installer/remover/Resources
./scripts/check-installer.sh "$PACKAGE" "$SERVER"
./scripts/check-remover.sh "$REMOVER"

if [[ -z "$UNSIGNED_APP" ]]; then
  for package in "$PACKAGE" "$REMOVER"; do
    pkgutil --check-signature "$package"
    xcrun notarytool submit "$package" --keychain-profile "$NOTARY_PROFILE" --wait
    # Fails when Apple refused the package, because then there is no ticket to staple.
    xcrun stapler staple "$package"
    spctl --assess --type install --verbose=2 "$package"
  done
fi
echo "built $PACKAGE and $REMOVER"
