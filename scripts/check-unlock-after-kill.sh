#!/usr/bin/env bash
# An unlock must end a Lock command that waits, also when the app was killed in between. An instrumentation test runs in
# the app's own process and ends with it, so this script runs the same test twice: the first run dies while the lock
# waits, the second goes on from what is stored. Run from apps/child-android.
set -u
app=com.osratech.child
row=com.familyshield.agent.escape.LockRecoveryInstrumentedTest#anUnlockEndsALockThatWaitedBeforeARestart
run() {
  adb shell am instrument -w -r -e "$1" true -e class "$row" "$app.test/androidx.test.runner.AndroidJUnitRunner" 2>&1 | tr -d '\r'
}
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -c
first=$(run dieWhileLockWaits)
waits=$(adb logcat -d -s OsraLockWaits:I)
# Android does not start an accessibility service again that it saw die. Switched off here, the next run starts it fresh.
adb shell settings delete secure enabled_accessibility_services > /dev/null
sleep 2
second=$(run afterTheKill)
log=$(adb logcat -d -v time | grep -E 'OsraLockWaits|LockRecovery|CommandDispatcher|TestRunner' | tail -60)
adb shell settings delete secure enabled_accessibility_services > /dev/null
adb uninstall "$app.test" > /dev/null
adb uninstall "$app" > /dev/null
fail() { printf '%s\n' "$first" "$second" "$log"; echo "::error::$1"; exit 1; }
grep -q 'killed while the lock waits' <<< "$waits" || fail "the first run never got to a waiting lock, so nothing was proven"
grep -qi 'process crashed' <<< "$first" || fail "the app process was not killed"
grep -q '^OK (1 test)' <<< "$second" || fail "after the kill the unlock did not end the waiting lock"
echo "PASS: lock waits, app killed, unlock ends it"
