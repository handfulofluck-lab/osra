#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
build_configs=app/build/generated/source/buildConfig
full_release="$build_configs/full/release/com/familyshield/agent/BuildConfig.java"
full_debug="$build_configs/full/debug/com/familyshield/agent/BuildConfig.java"
play_release="$build_configs/play/release/com/familyshield/agent/BuildConfig.java"
staging=https://api.staging.osratech.com
production=https://api.osratech.com
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# Structurally valid fixture public bytes only. The APK signing configuration is left alone.
export OSRA_FULL_UPDATE_STAGING_KEY="$(printf '%064x' 1)"
export OSRA_FULL_UPDATE_M1="$(printf '%064x' 2)"
export OSRA_FULL_UPDATE_M2="$(printf '%064x' 3)"
export OSRA_FULL_UPDATE_STAGING_KEY_ID=s1
export OSRA_FULL_UPDATE_STAGING_RELEASE=https://github.com/handfulofluck-lab/osra/releases/download/staging-child-latest
export OSRA_FULL_UPDATE_STAGING_ASSET_HOST=release-assets.githubusercontent.com

assert_refused() {
    local channel=$1 api_base=$2 expected_base=$3
    shift 3
    if OSRA_FULL_UPDATE_CHANNEL="$channel" OSRA_API_BASE="$api_base" \
        ./gradlew --console=plain "$@" --dry-run :app:generateFullReleaseBuildConfig > "$log" 2>&1 ||
        ! grep -Fq "The $channel Full update channel requires OSRA_API_BASE=$expected_base" "$log"; then
        cat "$log" >&2
        echo "Expected the $channel update channel to refuse API base '$api_base'" >&2
        exit 1
    fi
    echo "Refused $channel update channel for API base '${api_base:-<unset>}'"
}

# Removing the Gradle API-base check must make these fail. The third case also
# catches replacing the exact staging origin check with a substring test.
assert_refused staging "$production" "$staging" "$@"
assert_refused production "$staging" "$production" "$@"
assert_refused staging "$production/staging" "$staging" "$@"
assert_refused staging "" "$staging" "$@"

OSRA_FULL_UPDATE_CHANNEL=staging OSRA_API_BASE="$staging" \
    ./gradlew --console=plain "$@" :app:generateFullReleaseBuildConfig :app:generateFullDebugBuildConfig :app:generatePlayReleaseBuildConfig
grep -Fq 'FULL_UPDATE_CHANNEL = "staging";' "$full_release"
grep -Fq "FULL_UPDATE_STAGING_KEY = \"$OSRA_FULL_UPDATE_STAGING_KEY\";" "$full_release"
grep -Fq 'FULL_UPDATE_STAGING_KEY_ID = "s1";' "$full_release"
# Mutant: bake the test endpoint or enable command-poll routing on every Full build.
grep -Fq 'STAGING_UPDATE_ROUTING = true;' "$full_release"
grep -Fq 'FULL_UPDATE_STAGING_TEST_APK = "https://github.com/handfulofluck-lab/osra/releases/download/staging-child-test/osra-child-full-staging-test.apk";' "$full_release"
grep -Fq 'FULL_UPDATE_M1 = "";' "$full_release"
grep -Fq 'FULL_UPDATE_M2 = "";' "$full_release"
grep -Fq 'FULL_UPDATE_CHANNEL = "";' "$full_debug"
grep -Fq 'FULL_UPDATE_STAGING_KEY = "";' "$full_debug"
grep -Fq 'PERMISSION_GUIDE_ENABLED = false;' "$play_release"
if grep -Fq 'FULL_UPDATE_' "$play_release"; then
    echo "Play release BuildConfig has Full updater fields" >&2
    exit 1
fi

OSRA_FULL_UPDATE_CHANNEL=production OSRA_API_BASE="$production" \
    ./gradlew --console=plain "$@" :app:generateFullReleaseBuildConfig
grep -Fq 'FULL_UPDATE_CHANNEL = "production";' "$full_release"
grep -Fq "FULL_UPDATE_M1 = \"$OSRA_FULL_UPDATE_M1\";" "$full_release"
grep -Fq "FULL_UPDATE_M2 = \"$OSRA_FULL_UPDATE_M2\";" "$full_release"
grep -Fq 'STAGING_UPDATE_ROUTING = false;' "$full_release"
# The family build shows the same guide for the permission pages as the builds our phones are tested with.
grep -Fq 'PERMISSION_GUIDE_ENABLED = true;' "$full_release"
for suffix in KEY KEY_ID RELEASE ASSET_HOST TEST_APK; do
    grep -Fq "FULL_UPDATE_STAGING_$suffix = \"\";" "$full_release"
done
echo "Full updater build isolation passed"
