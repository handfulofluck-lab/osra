#!/usr/bin/env bash
# An SOS that was pressed must be sent, also when the app is ended during the countdown. An instrumentation test runs in
# the app's own process and ends with it, so this script runs the same test twice: the first run dies during the
# countdown, the second goes on from what is stored. Run from apps/child-android.
set -u
app=com.osratech.child
row=com.familyshield.agent.escape.EmergencyScreensInstrumentedTest#aSavedPressIsSentAfterTheAppWasEnded
run() {
  adb shell am instrument -w -r -e "$1" true -e class "$row" "$app.test/androidx.test.runner.AndroidJUnitRunner" 2>&1 | tr -d '\r'
}
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -c
first=$(run dieDuringCountdown)
killed=$(adb logcat -d -s OsraSosKill:I)
# Android does not start an accessibility service again that it saw die. Switched off here, the next run starts it fresh.
adb shell settings delete secure enabled_accessibility_services > /dev/null
sleep 2
second=$(run afterTheKill)
log=$(adb logcat -d -v time | grep -E 'OsraSosKill|Sos[A-Z]|TestRunner' | tail -60)
adb shell settings delete secure enabled_accessibility_services > /dev/null
adb uninstall "$app.test" > /dev/null
adb uninstall "$app" > /dev/null
fail() { printf '%s\n' "$first" "$second" "$log"; echo "::error::$1"; exit 1; }
grep -q 'killed during the countdown' <<< "$killed" || fail "the first run never got to a running countdown, so nothing was proven"
grep -qi 'process crashed' <<< "$first" || fail "the app process was not killed"
grep -q '^OK (1 test)' <<< "$second" || fail "after the kill the saved press was not sent once"
echo "PASS: SOS pressed, app killed during the countdown, one alert arrives"
