#!/usr/bin/env bash
# osra-security#219: the notification cases that end the app's process, one test at a time on a running emulator.
# Run from apps/child-android after connectedPlayDebugAndroidTest, which builds both APKs and removes the app again.
set -euo pipefail

PKG=com.osratech.child
CLASS=com.familyshield.agent.escape.NoticeOffPhasesInstrumentedTest
PERMISSION=android.permission.POST_NOTIFICATIONS

failed=0

# A failed phase does not stop the next one, so one run shows every problem. The script fails at the end.
phase() {
  local out
  echo "== $1"
  adb logcat -c || true
  # The end of a test kills the app, and Android does not start an accessibility service again that it saw die. Switched off
  # here and on again by the test, it starts fresh.
  adb shell settings delete secure enabled_accessibility_services >/dev/null
  adb shell settings put secure accessibility_enabled 0
  sleep 2
  out="$(adb shell am instrument -w -e class "$CLASS#$1" "$PKG.test/androidx.test.runner.AndroidJUnitRunner" | tr -d '\r')"
  echo "$out"
  if ! grep -q '^OK (1 test)$' <<<"$out"; then
    echo "::error::$1 did not pass"
    failed=1
    echo "-- the app's log"
    adb logcat -d -v time | grep -E 'okhttp|UsageReporter|WM-|MonitoringNotice|TamperAlert|AndroidRuntime|ConsentState' | tail -80 || true
  fi
}

boot_id() { adb shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r' || true; }

restart_phone() {
  local before now
  before="$(boot_id)"
  adb reboot
  for _ in $(seq 1 90); do
    sleep 2
    now="$(boot_id)"
    if [ -n "$now" ] && [ "$now" != "$before" ] && [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then
      adb shell wm dismiss-keyguard
      return 0
    fi
  done
  echo "::error::the emulator did not restart within three minutes"
  exit 1
}

adb uninstall "$PKG" >/dev/null 2>&1 || true
adb uninstall "$PKG.test" >/dev/null 2>&1 || true
adb install -t app/build/outputs/apk/play/debug/app-play-debug.apk
adb install -t app/build/outputs/apk/androidTest/play/debug/app-play-debug-androidTest.apk

phase phase1_refusedAtSetup
adb shell pm grant "$PKG" "$PERMISSION"
phase phase2_setupIsFinishedWithTheNoticeUp
adb shell pm revoke "$PKG" "$PERMISSION"
phase phase3_offForTheWholeApp
restart_phone
phase phase4_restartedWhileOff
adb shell pm grant "$PKG" "$PERMISSION"
phase phase5_onAgain
[ "$failed" = 0 ] || exit 1
echo "All notification phases passed"
