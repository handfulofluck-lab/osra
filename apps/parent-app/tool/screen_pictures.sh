#!/usr/bin/env bash
# Pictures of every Parent app screen in 7 languages, light and dark, at normal and 200 % text, and a check
# that no text is newly cut off. Uses a made-up family; needs no server and no phone.
#
#   tool/screen_pictures.sh                       all languages, about 4 minutes on 4 cores
#   OSRA_SCREENS_ONLY='^settings' ...             only screens whose name matches (no pass/fail report)
#   OSRA_SCREENS_CLOCK=24 ...                      every language with a 24-hour clock (or 12)
#   tool/screen_pictures.sh --accept              also rewrite test/screens/known_cut_text.txt
set -euo pipefail
cd "$(dirname "$0")/.."
export OSRA_SCREENS_DIR="${OSRA_SCREENS_DIR:-$PWD/build/screen-pictures}"
rm -rf "${OSRA_SCREENS_DIR:?}"/{en,ar,tr,ur,id,ms,fr}

# The made-up day starts in the middle of the morning wherever and whenever this runs, so "today" on the
# screens never depends on the hour.
hour=$((10#$(date -u +%H)))
export TZ="DAY$((hour - 10))"

# Same switches as the store build in .github/workflows/parent-app.yml.
flutter test --no-pub --concurrency="$(getconf _NPROCESSORS_ONLN)" --reporter=failures-only \
  --dart-define=OSRA_UX_FINAL=true \
  --dart-define=API_BASE=https://api.example.com \
  test/screens/pictures/*.dart

if [[ -n "${OSRA_SCREENS_ONLY:-}" ]]; then
  echo "Pictures are in $OSRA_SCREENS_DIR"
  exit 0
fi
failed=0
dart run tool/screen_report.dart "$OSRA_SCREENS_DIR" "$@" || failed=1
flutter test --no-pub test/screens/complete.dart || failed=1
exit "$failed"
