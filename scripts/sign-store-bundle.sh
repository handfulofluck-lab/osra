#!/usr/bin/env bash
# Signs one Google Play bundle with the store upload key (#741). Runs only in the `sign-store-bundle` jobs, which
# hold the key through the `store-signing` environment and run no Gradle, Flutter or third-party code.
#
#   sign-store-bundle.sh <built.aab> <signed.aab> <package> <versionCode> <sha256 of the built bundle>
#
# The bundle must be the file that this run's build job made, for the expected app and build number. Its debug
# signature is taken out, the upload key signs, and the result must carry exactly the expected certificate.
set -euo pipefail
[ -z "${JAVA_HOME:-}" ] || PATH="$JAVA_HOME/bin:$PATH"

IN="${1:?the built bundle}"
OUT="${2:?where the signed bundle goes}"
PACKAGE="${3:?the expected package}"
VERSION="${4:?the expected versionCode}"
BUILT="${5:?the sha256 that the build job recorded}"
fail() { echo "::error::$1"; exit 1; }

[ "${GITHUB_REF:-}" = "refs/heads/main" ] || fail "store bundles are signed on main only"
for NAME in OSRA_UPLOAD_KEYSTORE_B64 OSRA_UPLOAD_KEYSTORE_PASSWORD OSRA_UPLOAD_KEY_ALIAS OSRA_UPLOAD_KEY_PASSWORD OSRA_UPLOAD_CERT_SHA256; do
  [ -n "${!NAME:-}" ] || fail "$NAME is not set in the store-signing environment, so there is no store bundle"
done
[ -f "$IN" ] || fail "$IN is missing"
DIGEST="$(node "$(dirname "$0")/bundle-identity.mjs" "$IN" "$PACKAGE" "$VERSION")"
[ "$DIGEST" = "$BUILT" ] || fail "the bundle is not the file that this run's build job made"

WORK="$(mktemp -d "${RUNNER_TEMP:-/tmp}/store-signing.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
KEYSTORE="$WORK/upload.jks"
(umask 077 && base64 -d <<<"$OSRA_UPLOAD_KEYSTORE_B64" > "$KEYSTORE") || fail "OSRA_UPLOAD_KEYSTORE_B64 is not base64"
sha256() { sed -n 's/^[[:space:]]*SHA256: //p' | head -1; }
WANT="$(keytool -list -v -keystore "$KEYSTORE" -storepass:env OSRA_UPLOAD_KEYSTORE_PASSWORD -alias "$OSRA_UPLOAD_KEY_ALIAS" 2>/dev/null | sha256)" || true
[ -n "$WANT" ] || fail "the upload keystore cannot be opened with the given password and alias"
[ "$WANT" = "$OSRA_UPLOAD_CERT_SHA256" ] || fail "the keystore holds another key than OSRA_UPLOAD_CERT_SHA256 names"

cp "$IN" "$WORK/bundle.aab"
# Files directly in META-INF that make up a jar signature. Everything else in the bundle stays as it was built.
mapfile -t OLD < <(unzip -Z1 "$WORK/bundle.aab" | grep -E '^META-INF/([^/]+\.(SF|RSA|DSA|EC)|MANIFEST\.MF)$' || true)
[ "${#OLD[@]}" -eq 0 ] || zip -q -d "$WORK/bundle.aab" "${OLD[@]}"
jarsigner -keystore "$KEYSTORE" -storepass:env OSRA_UPLOAD_KEYSTORE_PASSWORD -keypass:env OSRA_UPLOAD_KEY_PASSWORD \
  -sigalg SHA256withRSA -digestalg SHA-256 "$WORK/bundle.aab" "$OSRA_UPLOAD_KEY_ALIAS" > "$WORK/sign.log" || fail "jarsigner refused the bundle"
jarsigner -verify "$WORK/bundle.aab" | grep -q '^jar verified' || fail "the signed bundle does not verify"
CERT="$(keytool -printcert -jarfile "$WORK/bundle.aab")"
[ "$(grep -c '^Signer #' <<<"$CERT")" -eq 1 ] || fail "the bundle carries more than one signer"
GOT="$(sha256 <<<"$CERT")"
[ "$GOT" = "$WANT" ] || fail "the bundle is not signed with the upload key"
mv "$WORK/bundle.aab" "$OUT"
grep -m1 '^Owner:' <<<"$CERT"
echo "$PACKAGE $VERSION from ${GITHUB_SHA:-an unnamed commit}: built sha256 $DIGEST, signed sha256 $(sha256sum "$OUT" | cut -d' ' -f1)"
