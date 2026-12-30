#!/bin/bash
# Pictures of every OSRA Kids page for the UI/UX Bureau, on this Mac's simulator (EveryPageScreenshotsTests).
# Usage, from apps/child-ios after `xcodegen generate --spec project.yml`:
#   scripts/picture-every-page.sh <new output folder> [simulator id]
set -euo pipefail
OUT="${1:?give a new output folder}"
if [ -e "$OUT" ]; then echo "$OUT already exists" >&2; exit 1; fi
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
DEVICE_ID="${2:-$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for r,l in d.items() if "iOS" in r for x in l if x["name"].startswith("iPhone")))')}"
xcrun simctl bootstatus "$DEVICE_ID" -b
for LANGUAGE in en ar; do
  TEST_RUNNER_OSRA_PAGES_DIR="$OUT" TEST_RUNNER_OSRA_PAGES_LANGUAGE="$LANGUAGE" \
    xcodebuild test -project OSRAAgent.xcodeproj -scheme OSRAAgent -destination "id=$DEVICE_ID" \
      -derivedDataPath .build/everyPageData -testLanguage "$LANGUAGE" \
      -only-testing:OSRAAgentHostedTests/EveryPageScreenshotsTests
  # A skipped test also ends green, so the list it writes at the end is the proof that it ran.
  test -s "$OUT/pages-$LANGUAGE.txt"
done
git rev-parse HEAD > "$OUT/commit.txt"
xcrun simctl list devices | grep "$DEVICE_ID" > "$OUT/simulator.txt"
echo "$(find "$OUT" -name '*.png' | wc -l) pictures in $OUT"
