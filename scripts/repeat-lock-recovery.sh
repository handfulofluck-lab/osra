#!/usr/bin/env bash
# Repeat branch only, never merged : the Lock recovery rows, six times, with the order of screens.
set -u
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -G 16M
for n in 1 2 3 4 5 6; do
  echo "ATTEMPT $n"
  adb shell settings delete secure enabled_accessibility_services > /dev/null
  adb shell settings put secure accessibility_enabled 0
  adb shell am force-stop com.osratech.child
  sleep 2
  adb logcat -c
  adb shell am instrument -w -r -e class com.familyshield.agent.escape.LockRecoveryInstrumentedTest com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner > out.txt 2>&1
  awk '/STATUS: test=/{t=$0} /STATUS: stack=/{s=$0} /STATUS_CODE: 0/{print "PASS " t} /STATUS_CODE: -[0-9]/{print "FAIL " t " | " s; s=""}' out.txt
  tail -3 out.txt
  adb logcat -d -b main,system,events,crash -v time | grep -E 'TestRunner|ServiceRecovery|LockRecovery|wm_(create|resume|pause|stop|finish|new_intent)|START u0|SosActivity|sos send|WM-WorkerWrapper.*familyshield' | cut -c1-260 | tail -330
done
