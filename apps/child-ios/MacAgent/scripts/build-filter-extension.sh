#!/usr/bin/env bash
#
# Build and sign the Mac content filter and the app that carries it (roadmap 5.9, step (iii), #988).
#
# It builds the same unsigned bundles CI builds, then embeds the two provisioning profiles and signs, the
# extension first and the app around it second. NOT run in CI: it needs a Developer ID Application identity and
# two Developer ID profiles. No identity, team id or profile is written to the repository.
#
# Usage, on the test Mac:
#   CODESIGN_IDENTITY="Developer ID Application: <name> (TEAMID)" \
#   HOST_PROFILE=/path/to/com.osratech.agent.host.provisionprofile \
#   FILTER_PROFILE=/path/to/com.osratech.agent.filter.provisionprofile \
#   ./scripts/build-filter-extension.sh
#
# Then copy the app to /Applications (the system refuses an extension from anywhere else) and run:
#   /Applications/OSRAMacHost.app/Contents/MacOS/OSRAMacHost activate
set -euo pipefail

cd "$(dirname "$0")/.."

IDENTITY="${CODESIGN_IDENTITY:-}"
OUT="${OUT_DIR:-.build/xcode}"
NE_VALUE="content-filter-provider-systemextension"
HOST_ID="com.osratech.agent.host"
FILTER_ID="com.osratech.agent.filter"

[[ -n "$IDENTITY" ]] || { echo "CODESIGN_IDENTITY is required (a Developer ID Application identity)" >&2; exit 2; }
command -v xcodegen >/dev/null || { echo "xcodegen is required" >&2; exit 2; }

TEAM="${DEVELOPMENT_TEAM:-$(printf '%s' "$IDENTITY" | sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p')}"
[[ -n "$TEAM" ]] || { echo "no team id in CODESIGN_IDENTITY; pass DEVELOPMENT_TEAM" >&2; exit 2; }
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || { echo "DEVELOPMENT_TEAM is not a team id (10 capital letters and digits)" >&2; exit 2; }

mkdir -p "$OUT/signing"

# A profile for the wrong bundle, or without the entitlement, still signs; the system then refuses to load the
# result. So each profile is read before anything is built.
check_profile() { # <profile> <bundle id> <variable name>
  [[ -f "$1" ]] || { echo "$3 must point to the Developer ID profile for $2" >&2; exit 2; }
  local plist="$OUT/signing/$2.profile.plist"
  security cms -D -i "$1" > "$plist"
  local app
  app="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$plist")"
  [[ "$app" == "$TEAM.$2" ]] || { echo "$3 is for another app or team, not for $2" >&2; exit 2; }
  /usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.networking.networkextension' "$plist" \
    > "$OUT/signing/$2.ne" 2>/dev/null || true
  grep -q "$NE_VALUE" "$OUT/signing/$2.ne" || { echo "$3 does not grant $NE_VALUE" >&2; exit 2; }
}
check_profile "${HOST_PROFILE:-}" "$HOST_ID" HOST_PROFILE
# Only the app may install the extension, so only its profile needs this one.
[[ "$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.system-extension.install' \
  "$OUT/signing/$HOST_ID.profile.plist" 2>/dev/null || true)" == "true" ]] \
  || { echo "HOST_PROFILE does not grant System Extension" >&2; exit 2; }
check_profile "${FILTER_PROFILE:-}" "$FILTER_ID" FILTER_PROFILE

xcodegen generate --spec project.yml
xcodebuild \
  -project OSRAMacAgent.xcodeproj \
  -scheme OSRAMacHost \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath "$OUT" \
  CODE_SIGNING_ALLOWED=NO \
  OSRA_TEAM_PREFIX="$TEAM." \
  build

APP="$OUT/Build/Products/Release/OSRAMacHost.app"
EXT="$APP/Contents/Library/SystemExtensions/$FILTER_ID.systemextension"
./scripts/check-filter-bundle.sh "$APP" "$TEAM."

# The tracked entitlements, plus the two identifiers Xcode would have added.
entitlements() { # <tracked file> <bundle id>
  local file="$OUT/signing/$2.entitlements"
  sed "s/\$(OSRA_TEAM_PREFIX)/$TEAM./g" "$1" > "$file"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM.$2" "$file"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM" "$file"
  plutil -lint "$file" >&2
  echo "$file"
}

sign() { # <bundle> <profile> <tracked entitlements> <bundle id>
  cp "$2" "$1/Contents/embedded.provisionprofile"
  codesign --force --timestamp --options runtime \
    --entitlements "$(entitlements "$3" "$4")" --sign "$IDENTITY" "$1"
  codesign -d --entitlements - --xml "$1" > "$OUT/signing/$4.signed" 2>/dev/null
  grep -q "$NE_VALUE" "$OUT/signing/$4.signed" || { echo "$4 was signed without $NE_VALUE" >&2; exit 1; }
}
# The app's signature covers the extension inside it, so the extension comes first.
sign "$EXT" "$FILTER_PROFILE" FilterExtension/OSRAFilter.entitlements "$FILTER_ID"
sign "$APP" "$HOST_PROFILE" Host/OSRAMacHost.entitlements "$HOST_ID"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "built and signed $APP"
echo "Next: scripts/build-installer.sh puts it in the package, or notarise it, copy it to /Applications and run its binary with 'activate'."
