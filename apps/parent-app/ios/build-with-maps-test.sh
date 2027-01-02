#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d "${TMPDIR:-/tmp}/osra-ios-maps-test.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/bin" "$work/tmp"
export PATH="$work/bin:$PATH" TMPDIR="$work/tmp"
build_script="$(dirname "$0")/build-with-maps.sh"
printf 'CODE_SIGN_STYLE = Manual\n' > "$work/signing.xcconfig"
export EXPECTED_XCCONFIG="$work/signing.xcconfig"

cat > "$work/bin/flutter" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${FLUTTER_RAN:-}" ]]; then touch "$FLUTTER_RAN"; fi
if [[ -n "${EXPECT_PLAN:-}" ]]; then
  [[ "$1 $2 $3 $4 $5" == "build ipa --release --dart-define=API_BASE=https://api.osratech.com --dart-define=OSRA_PLAN=true" ]]
  exit 0
fi
if [[ -n "${EXPECT_IPA:-}" ]]; then
  [[ "$#" == 5 && "$1 $2 $3 $4" == "build ipa --release --dart-define=API_BASE=https://api.example.com" ]]
  grep -Fxq '{"MAPS_API_KEY":"fake-ios-maps-key"}' "${5#*=}"
  exit 0
fi
[[ "$1 $2 $3" == "build ios --release" ]]
[[ ! ${MAPS_IOS_API_KEY+x} ]]
if [[ -n "${EXPECT_MAPS:-}" ]]; then
  [[ "$4 $5" == "--no-codesign --dart-define=OSRA_TEST=true" ]]
  [[ "$6" == --dart-define-from-file=* ]]
  grep -Fxq '{"MAPS_API_KEY":"fake-ios-maps-key"}' "${6#*=}"
  grep -Fxq "#include \"$EXPECTED_XCCONFIG\"" "$XCODE_XCCONFIG_FILE"
  grep -Fxq 'MAPS_API_KEY = fake-ios-maps-key' "$XCODE_XCCONFIG_FILE"
else
  [[ "$#" == 4 && "$4" == "--no-codesign" ]]
  [[ "$XCODE_XCCONFIG_FILE" == "$EXPECTED_XCCONFIG" ]]
fi
exit "${FLUTTER_EXIT:-0}"
EOF
chmod +x "$work/bin/flutter"

export XCODE_XCCONFIG_FILE="$EXPECTED_XCCONFIG"
# Removing the missing-key notice must fail this assertion.
no_maps_notice='iOS build has no Maps key. The Family map will be unavailable in this build.'
MAPS_IOS_API_KEY= bash "$build_script" ios --release --no-codesign 2> "$work/no-maps.log"
grep -Fxq "$no_maps_notice" "$work/no-maps.log"
# A notice outside the missing-key branch would also fail the keyed case.
EXPECT_MAPS=1 MAPS_IOS_API_KEY=fake-ios-maps-key \
  bash "$build_script" ios --release --no-codesign --dart-define=OSRA_TEST=true 2> "$work/maps.log"
if grep -Fxq "$no_maps_notice" "$work/maps.log"; then
  echo "The iOS build reported a missing Maps key with a key supplied" >&2
  exit 1
fi
status=0
EXPECT_MAPS=1 FLUTTER_EXIT=17 MAPS_IOS_API_KEY=fake-ios-maps-key \
  bash "$build_script" ios --release --no-codesign --dart-define=OSRA_TEST=true || status=$?
[[ "$status" == 17 ]]
[[ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]]
if MAPS_IOS_API_KEY=fake-ios-maps-key bash "$build_script" ios --release \
    --no-codesign --dart-define=MAPS_API_KEY=other-key >/dev/null 2>&1; then
  echo "A second Maps Dart define unexpectedly succeeded" >&2
  exit 1
fi

# A store build (.ipa) stops without Google's key, and with a switch of the test builds.
printf '{"OSRA_TEST_OSM_MAPS":"true"}\n' > "$work/osm.json"
printf '{"OSRA_FULL_CHILD_HELP":"true"}\n' > "$work/full-help.json"
refused() {
  local expected=$1; shift
  rm -f "$work/flutter-ran"
  if FLUTTER_RAN="$work/flutter-ran" bash "$build_script" ipa --release "$@" > "$work/refused.log" 2>&1 \
      || [[ -e "$work/flutter-ran" ]]; then
    echo "A store build unexpectedly started: $*" >&2
    exit 1
  fi
  grep -Fq "$expected" "$work/refused.log"
}
MAPS_IOS_API_KEY= refused 'needs MAPS_IOS_API_KEY'
export MAPS_IOS_API_KEY=fake-ios-maps-key
refused 'test builds only' --dart-define=OSRA_TEST_OSM_MAPS=true
refused 'test builds only' --dart-define OSRA_TEST_OSM_MAPS=true
refused 'test builds only' --dart-define-from-file="$work/osm.json"
refused 'test builds only' --dart-define-from-file "$work/osm.json"
refused 'OSRA_FULL_CHILD_HELP is for test builds only' --dart-define=OSRA_FULL_CHILD_HELP=true
refused 'OSRA_FULL_CHILD_HELP is for test builds only' --dart-define-from-file="$work/full-help.json"

# It also stops without exactly one https:// server address (#633).
address=--dart-define=API_BASE=https://api.example.com
printf '{"API_BASE":"https://api.example.com"}\n' > "$work/address.json"
refused 'needs one --dart-define=API_BASE'
refused 'needs one --dart-define=API_BASE' "$address" --dart-define API_BASE=http://api.example.com
refused 'not in a file' "$address" --dart-define-from-file="$work/address.json"
# A setting that only looks like the address is not the address.
refused 'nothing else named like it' --dart-define=OTHER_API_BASE=https://api.example.com
refused 'nothing else named like it' --dart-define=OTHER=API_BASE=https://api.example.com
refused 'nothing else named like it' --dart-define OTHER_API_BASE=https://api.example.com
refused 'nothing else named like it' "$address" --dart-defines=API_BASE=http://api.example.com
refused 'nothing else named like it' -D API_BASE=https://api.example.com
refused 'must be https://' --dart-define API_BASE=http://api.example.com
refused 'test builds only' "$address" --dart-define=OSRA_TEST_OSM_MAPS=true
refused 'must be https://' --dart-define=API_BASE=http://marker-3f9.example.com
if grep -q 'marker-3f9' "$work/refused.log"; then
  echo "A rejected server address was printed" >&2
  exit 1
fi
for wrong in '' http://api.example.com https:// api.example.com 'https://a b' https://user@api.example.com; do
  refused 'must be https://' "--dart-define=API_BASE=$wrong"
done
# With the Family plan screen on it takes the live address only: not none, another host, a longer name, http, or two.
live=--dart-define=API_BASE=https://api.osratech.com
plan=--dart-define=OSRA_PLAN=true
printf '{"OSRA_PLAN":"true"}\n' > "$work/plan.json"
refused 'needs one --dart-define=API_BASE' "$plan"
refused 'OSRA_PLAN needs the production server' "$address" "$plan"
refused 'OSRA_PLAN needs the production server' "$address" --dart-define OSRA_PLAN=true
refused 'OSRA_PLAN needs the production server' "$address" --dart-define-from-file="$work/plan.json"
refused 'OSRA_PLAN needs the production server' "$live.example.com" "$plan"
refused 'must be https://' --dart-define=API_BASE=http://api.osratech.com "$plan"
refused 'needs one --dart-define=API_BASE' "$live" "$address" "$plan"
refused 'needs one --dart-define=API_BASE' "$address" "$live" "$plan"
FLUTTER_RAN="$work/plan-ran" EXPECT_PLAN=1 bash "$build_script" ipa --release "$live" "$plan" > "$work/plan.log"
[[ -e "$work/plan-ran" ]]
EXPECT_IPA=1 bash "$build_script" ipa --release "$address" > "$work/ipa.log"
grep -Fxq 'Server address in this build: https://api.example.com' "$work/ipa.log"
unset MAPS_IOS_API_KEY
echo "iOS Maps build wrapper passed: missing key, both build inputs, signing settings, store refusals, and cleanup"
