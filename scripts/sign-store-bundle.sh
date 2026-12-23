#!/usr/bin/env bash
# Signs one Google Play bundle with the store upload key (#741). Runs only in the `sign-store-bundle` jobs, which
# hold the key through the `store-signing` environment and run no Gradle, Flutter or third-party code.
#
#   sign-store-bundle.sh <built.aab> <signed.aab>
#
# The build signs with a throwaway debug key. That signature is taken out, the upload key signs, and the result
# must carry exactly the certificate of the key that was given.
set -euo pipefail
[ -z "${JAVA_HOME:-}" ] || PATH="$JAVA_HOME/bin:$PATH"

IN="${1:?the built bundle}"
OUT="${2:?where the signed bundle goes}"
fail() { echo "::error::$1"; exit 1; }

[ "${GITHUB_REF:-}" = "refs/heads/main" ] || fail "store bundles are signed on main only"
for NAME in OSRA_UPLOAD_KEYSTORE_B64 OSRA_UPLOAD_KEYSTORE_PASSWORD OSRA_UPLOAD_KEY_ALIAS OSRA_UPLOAD_KEY_PASSWORD; do
  [ -n "${!NAME:-}" ] || fail "$NAME is not set in the store-signing environment, so there is no store bundle"
done
[ -f "$IN" ] || fail "$IN is missing"

WORK="$(mktemp -d "${RUNNER_TEMP:-/tmp}/store-signing.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
KEYSTORE="$WORK/upload.jks"
(umask 077 && base64 -d <<<"$OSRA_UPLOAD_KEYSTORE_B64" > "$KEYSTORE") || fail "OSRA_UPLOAD_KEYSTORE_B64 is not base64"
sha256() { sed -n 's/^[[:space:]]*SHA256: //p' | head -1; }
WANT="$(keytool -list -v -keystore "$KEYSTORE" -storepass:env OSRA_UPLOAD_KEYSTORE_PASSWORD -alias "$OSRA_UPLOAD_KEY_ALIAS" 2>/dev/null | sha256)" || true
[ -n "$WANT" ] || fail "the upload keystore cannot be opened with the given password and alias"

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
echo "signed with the store upload key; sha256 $(sha256sum "$OUT" | cut -d' ' -f1)"
