#!/usr/bin/env bash
set -euo pipefail

materialise_ci_test_signing() {
  if [[ "${GITHUB_REF:-}" != "refs/heads/main" ]]; then
    echo "No protected CI test key outside main: using the ordinary debug signer"
    return 0
  fi

  local names=(
    OSRA_CI_TEST_KEYSTORE_B64
    OSRA_CI_TEST_KEYSTORE_PASSWORD
    OSRA_CI_TEST_KEY_ALIAS
    OSRA_CI_TEST_KEY_PASSWORD
    OSRA_CI_TEST_CERT_SHA256
    RUNNER_TEMP
  )
  local missing=()
  local name
  for name in "${names[@]}"; do
    if [[ -z "${!name:-}" ]]; then
      missing+=("$name")
    fi
  done
  if (( ${#missing[@]} > 0 )); then
    printf '::error::main CI test signing is incomplete; missing: %s\n' "${missing[*]}" >&2
    return 1
  fi
  if [[ ! "$OSRA_CI_TEST_CERT_SHA256" =~ ^[0-9A-Fa-f]{64}$ ]]; then
    echo '::error::OSRA_CI_TEST_CERT_SHA256 must be exactly 64 hexadecimal characters' >&2
    return 1
  fi
  if [[ ! -d "$RUNNER_TEMP" ]]; then
    echo '::error::RUNNER_TEMP must name an existing runner-temp directory' >&2
    return 1
  fi

  export OSRA_CI_TEST_KEYSTORE
  OSRA_CI_TEST_KEYSTORE="$(mktemp "$RUNNER_TEMP/osra-ci-test-signing.XXXXXX.p12")"
  trap 'rm -f "$OSRA_CI_TEST_KEYSTORE"' EXIT
  printf '%s' "$OSRA_CI_TEST_KEYSTORE_B64" | base64 --decode > "$OSRA_CI_TEST_KEYSTORE"
  export OSRA_CI_TEST_KEYSTORE_PASSWORD OSRA_CI_TEST_KEY_ALIAS OSRA_CI_TEST_KEY_PASSWORD
  unset OSRA_CI_TEST_KEYSTORE_B64
  echo "CI test signing is ready for this build step; the temporary file is removed on exit"
}

verify_ci_test_signing() {
  if [[ "${GITHUB_REF:-}" != "refs/heads/main" ]]; then
    echo "No protected CI test fingerprint outside main: keeping the ordinary debug signer"
    return 0
  fi
  if [[ -z "${OSRA_CI_TEST_CERT_SHA256:-}" ]]; then
    echo '::error::OSRA_CI_TEST_CERT_SHA256 is required for signer verification' >&2
    return 1
  fi
  if [[ ! "$OSRA_CI_TEST_CERT_SHA256" =~ ^[0-9A-Fa-f]{64}$ ]]; then
    echo '::error::OSRA_CI_TEST_CERT_SHA256 must be exactly 64 hexadecimal characters' >&2
    return 1
  fi
  if (( $# == 0 )); then
    echo '::error::at least one debug APK is required for signer verification' >&2
    return 1
  fi
  if [[ -z "${APKSIGNER:-}" ]]; then
    # Hosted images differ: some set ANDROID_HOME, some only ANDROID_SDK_ROOT, and a step env can set
    # ANDROID_HOME to an empty value. Try each SDK root, then PATH, and fail loudly if none has apksigner.
    local root candidate
    for root in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" /usr/local/lib/android/sdk "${HOME:-/nonexistent}/Android/Sdk"; do
      [[ -n "$root" && -d "$root/build-tools" ]] || continue
      candidate="$(ls "$root"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1 || true)"
      if [[ -n "$candidate" ]]; then
        APKSIGNER="$candidate"
        break
      fi
    done
    if [[ -z "${APKSIGNER:-}" ]]; then
      APKSIGNER="$(command -v apksigner || true)"
    fi
    if [[ -z "${APKSIGNER:-}" ]]; then
      echo '::error::apksigner not found under ANDROID_HOME, ANDROID_SDK_ROOT, /usr/local/lib/android/sdk or PATH' >&2
      return 1
    fi
  fi

  local expected
  expected="$(printf '%s' "$OSRA_CI_TEST_CERT_SHA256" | tr '[:upper:]' '[:lower:]')"
  local apk actual
  for apk in "$@"; do
    if [[ ! -f "$apk" ]]; then
      printf '::error::debug APK is missing: %s\n' "$apk" >&2
      return 1
    fi
    local certs status=0
    certs="$("$APKSIGNER" verify --print-certs "$apk" 2>&1)" || status=$?
    if (( status != 0 )); then
      printf '::error::apksigner could not verify the debug APK (exit %s): %s\n' "$status" "$apk" >&2
      printf '%s\n' "$certs" | head -20 >&2 || true
      return 1
    fi
    # apksigner's heading for the first signer differs by Build Tools version: 35 prints
    # "Signer #1 certificate …", 37 prints "V2 Signer: certificate …" (#1497), and some builds label by SDK range.
    actual="$(printf '%s\n' "$certs" | awk '/^(Signer #1|V[0-9.]+ Signer( #1)?:|Signer \(minSdkVersion=[^)]*\)) certificate SHA-256 digest: /{print $NF; exit}')"
    if [[ ! "$actual" =~ ^[0-9A-Fa-f]{64}$ ]]; then
      printf '::error::could not read the debug APK certificate: %s\n' "$apk" >&2
      printf '%s\n' "$certs" | head -20 >&2 || true
      return 1
    fi
    actual="$(printf '%s' "$actual" | tr '[:upper:]' '[:lower:]')"
    if [[ "$actual" != "$expected" ]]; then
      printf '::error::debug APK signer does not match the expected CI-test certificate: %s\n' "$apk" >&2
      return 1
    fi
  done
  printf '%s debug APK signer(s) verified against the expected CI-test certificate\n' "$#"
}

if [[ "${1:-}" == "--verify" ]]; then
  shift
  verify_ci_test_signing "$@"
else
  materialise_ci_test_signing
fi
