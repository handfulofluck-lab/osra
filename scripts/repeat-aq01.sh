#!/usr/bin/env bash
# Repeat branch only, never merged (#741 AQ01): the Ring and SOS rows, over and over, with the device log of each AQ01 row that fails.
set -u
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -G 16M
p=com.familyshield.agent.escape
row=aq01_sosCountdownCanBeCanceledAndResistsFastPocketDialTaps
end=$((SECONDS + 3000))
n=0
printed=0
while [ $SECONDS -lt $end ]; do
  n=$((n + 1))
  echo "ATTEMPT $n"
  adb shell settings delete secure enabled_accessibility_services > /dev/null
  adb shell settings put secure accessibility_enabled 0
  adb shell am force-stop com.osratech.child
  sleep 2
  adb logcat -c
  adb shell am instrument -w -r -e class "$p.RingEdgeEscapeInstrumentedTest,$p.RingEscapeInstrumentedTest,$p.SosEscapeInstrumentedTest" com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner > out.txt 2>&1
  awk '/STATUS: test=/{t=$0} /STATUS: stack=/{s=$0} /STATUS_CODE: 0/{print "PASS " t} /STATUS_CODE: -[0-9]/{print "FAIL " t " | " s; s=""}' out.txt
  adb logcat -d -b main,system,events,crash -v time > log.txt
  sos=$(grep -c "wm_on_resume_called.*SosActivity" log.txt)
  echo "sos resumed $sos"
  if awk '/STATUS: test=/{t=$0} /STATUS_CODE: -[0-9]/{print t}' out.txt | grep -q "$row" || [ $printed = 0 ]; then
    printed=1
    echo "LOG BEGIN $n"
    awk -v r="$row" '/TestRunner.*(started|finished): parentStopCommand/{f=1} f; /TestRunner.*finished: /&&index($0,r){exit}' log.txt \
      | grep -E 'TestRunner|wm_|am_(anr|crash|kill|proc|low)|ActivityTaskManager|ActivityManager|OsraBlockTrace|OsraLock|AccessibilityMonitor|SosActivity|RingActivity|AndroidRuntime|WindowManager' | cut -c1-330 | tail -350
    echo "LOG END $n"
  fi
done
echo "ATTEMPTS $n"
