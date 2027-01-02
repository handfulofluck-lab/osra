#!/usr/bin/env bash
set +x
set -euo pipefail

maps_key=${MAPS_IOS_API_KEY:-}
unset MAPS_IOS_API_KEY

# An .ipa is what goes to the App Store. The signed privacy text names Google Maps only, so it needs Google's
# map key and may not carry the switches of the test builds: OpenStreetMap (lib/features/map/map_engine.dart) and
# the "Install anyway" help for OSRA Kids Full (lib/widgets/play_protect_update_card.dart).
test_switches='OSRA_TEST_OSM_MAPS|OSRA_FULL_CHILD_HELP'
refuse_test_switch() {
  echo "$1 is for test builds only, not for a store build" >&2
  exit 1
}
if [[ "${1:-}" == ipa ]]; then
  if [[ -z "$maps_key" ]]; then
    echo "A store build needs MAPS_IOS_API_KEY: without it the app has no map" >&2
    exit 1
  fi
  # The same check as "OSRA_API_BASE must start with https://" in parent-app.yml (#633). A build without an address
  # lets anyone type one in on the sign-in page. Flutter lets a later value replace an earlier one, so one only.
  addresses=0
  api_base=
  plan=
  previous=
  for arg in "$@"; do
    # The rejected value is never printed: these lines end up in build logs.
    if [[ "$arg" == --dart-define=API_BASE=* || ( "$previous" == --dart-define && "$arg" == API_BASE=* ) ]]; then
      addresses=$((addresses + 1))
      api_base=${arg#*API_BASE=}
    elif [[ "$arg" == *API_BASE=* ]]; then
      echo "Give the server address only as --dart-define=API_BASE=https://..., nothing else named like it" >&2
      exit 1
    fi
    if [[ "$arg" == *OSRA_PLAN=* && "$arg" != *OSRA_PLAN=false ]]; then plan=on; fi
    defines_file=
    case "$arg" in
      *OSRA_TEST_OSM_MAPS=*) refuse_test_switch OSRA_TEST_OSM_MAPS ;;
      *OSRA_FULL_CHILD_HELP=*) refuse_test_switch OSRA_FULL_CHILD_HELP ;;
      --dart-define-from-file=*) defines_file=${arg#*=} ;;
      *) if [[ "$previous" == --dart-define-from-file ]]; then defines_file=$arg; fi ;;
    esac
    if [[ -n "$defines_file" ]] && found=$(grep -Eom1 "$test_switches" "$defines_file"); then
      refuse_test_switch "$found"
    fi
    if [[ -n "$defines_file" ]] && grep -q 'API_BASE' "$defines_file"; then
      echo "Give a store build its server address as --dart-define=API_BASE=https://..., not in a file" >&2
      exit 1
    fi
    if [[ -n "$defines_file" ]] && grep -q 'OSRA_PLAN' "$defines_file"; then plan=on; fi
    previous=$arg
  done
  if [[ "$addresses" != 1 ]]; then
    echo "A store build needs one --dart-define=API_BASE=https://..., and has $addresses" >&2
    exit 1
  fi
  https_server='^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?/?$'
  if [[ ! "$api_base" =~ $https_server ]]; then
    echo "API_BASE must be https:// and a server name, and nothing else" >&2
    exit 1
  fi
  # The Family plan screen takes real money, and only production may confirm it (the same rule as in
  # android/app/build.gradle.kts).
  if [[ -n "$plan" && "$api_base" != https://api.osratech.com ]]; then
    echo "OSRA_PLAN needs the production server: --dart-define=API_BASE=https://api.osratech.com" >&2
    exit 1
  fi
  echo "Server address in this build: $api_base"
fi

if [[ -z "$maps_key" ]]; then
  printf '%s\n' 'iOS build has no Maps key. The Family map will be unavailable in this build.' >&2
  exec flutter build "$@"
fi

case "$maps_key" in
  *[!A-Za-z0-9_-]*)
    echo "Invalid iOS Maps key format" >&2
    exit 1
    ;;
esac

for arg in "$@"; do
  case "$arg" in
    MAPS_API_KEY=*|--dart-define=MAPS_API_KEY=*|--verbose|-v)
      echo "Use the iOS Maps build secret and non-verbose Flutter output" >&2
      exit 1
      ;;
  esac
done

umask 077
work=$(mktemp -d "${TMPDIR:-/tmp}/osra-ios-maps.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

# Preserve any additional settings supplied by a signed-build caller.
if [[ -n "${XCODE_XCCONFIG_FILE:-}" ]]; then
  existing=$XCODE_XCCONFIG_FILE
  if [[ "$existing" != /* ]]; then
    existing="$PWD/$existing"
  fi
  printf '#include "%s"\n' "$existing" > "$work/maps.xcconfig"
fi
printf 'MAPS_API_KEY = %s\n' "$maps_key" >> "$work/maps.xcconfig"
printf '{"MAPS_API_KEY":"%s"}\n' "$maps_key" > "$work/maps.json"
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  # Actions masks the secret value. Flutter also writes the encoded define.
  printf '::add-mask::%s\n' "$(printf 'MAPS_API_KEY=%s' "$maps_key" | base64 | tr -d '\r\n')"
fi
unset maps_key

XCODE_XCCONFIG_FILE="$work/maps.xcconfig" \
  flutter build "$@" --dart-define-from-file="$work/maps.json"
