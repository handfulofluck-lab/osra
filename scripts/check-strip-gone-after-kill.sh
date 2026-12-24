#!/usr/bin/env bash
# osra-security#161: the strip over the status bar must not outlive OSRA. The instrumentation test runs inside the app's
# own process, so it cannot look after that process has been killed; this script does. Run from apps/child-android.
set -u
app=com.osratech.child
strip=OsraStatusBarStrip
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -c
adb shell am instrument -w -r -e dieWithStrip true \
  -e class com.familyshield.agent.escape.StatusBarStripInstrumentedTest#strip_showsOverLockAndGoesWhenLockEnds \
  $app.test/androidx.test.runner.AndroidJUnitRunner > strip-kill.txt 2>&1
left=1
for _ in $(seq 1 10); do
  windows=$(adb shell dumpsys window windows)
  echo "$windows" | grep -q 'Window #' || { echo "::error::the window list could not be read"; exit 1; }
  if ! echo "$windows" | grep -q "$strip"; then left=0; break; fi
  sleep 0.5
done
log=$(adb logcat -d -s "$strip:I")
adb shell settings delete secure enabled_accessibility_services > /dev/null
adb uninstall $app.test > /dev/null
adb uninstall $app > /dev/null
echo "$log" | grep -q 'strip shown' || { cat strip-kill.txt; echo "::error::the strip was never shown, so nothing was proven"; exit 1; }
# It may go and come back while Lock is still opening. What counts is that it was up when the app was killed.
echo "$log"
last=$(echo "$log" | grep -E 'strip shown|strip removed' | tail -1)
case "$last" in *'strip shown'*) ;; *) echo "::error::the app removed the strip itself, so the kill was not tested"; exit 1;; esac
grep -qi 'process crashed' strip-kill.txt || { cat strip-kill.txt; echo "::error::the app process was not killed"; exit 1; }
[ $left = 0 ] || { echo "::error::the strip is still on the screen after the app was killed"; exit 1; }
echo "PASS: strip shown, app killed, strip gone"
