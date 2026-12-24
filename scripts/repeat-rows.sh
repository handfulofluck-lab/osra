#!/usr/bin/env bash
# Trial branch only, never merged: the SOS and dialer rows, over and over, on one emulator. $1 = fix, or without (the fix taken out).
set -u
if [ "${1:-fix}" = without ]; then
  python3 - <<'E'
p='app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt'
s=open(p).read()
a='''    private fun emergencyScreenOpen(): Boolean = SosActivity.isOpenOrOpening ||
        com.familyshield.agent.commands.LockActivity.dialerOpening.remainingMs(SystemClock.elapsedRealtime()) > 0L'''
assert a in s
s=s.replace(a,'    private fun emergencyScreenOpen(): Boolean = SosActivity.isShowing')
s=s.replace('SosActivity.isOpenOrOpening','SosActivity.isShowing').replace('service.main.postDelayed(service.sosOpenedCheck, com.familyshield.agent.sos.SosOpening.REOPEN_AFTER_MS)','').replace('if (waitsForDialer(snapshot)) return','')
open(p,'w').write(s)
E
fi
if [ "${1:-fix}" = cancel ]; then
  python3 - <<'E'
p='app/src/androidTest/java/com/familyshield/agent/escape/EmergencyScreensInstrumentedTest.kt'
s=open(p).read()
a='            val cancel = device.wait(Until.findObject(cancelInNotice()), 3_000L)\n'
assert s.count(a)==1
s=s.replace(a,a+'            if (cancel != null) EscapeTestSupport.runShell(instrumentation, "screencap -p /data/local/tmp/notice-${System.currentTimeMillis()}.png")\n')
open(p,'w').write(s)
E
fi
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -G 64M
C=com.familyshield.agent.escape
rows=$C.EmergencyScreensInstrumentedTest#theNoticeStaysInThePanel,$C.EmergencyScreensInstrumentedTest#comingBackShowsTheSameCountdown,$C.LockRecoveryInstrumentedTest#theSosArrivesWithADarkScreen,$C.LockRecoveryInstrumentedTest#theScreenStaysDarkRightAfterTheCountdown,$C.EmergencyScreensInstrumentedTest#anSosArrivesWhenTheChildLeavesAfterOneSecond,$C.EmergencyScreensInstrumentedTest#anSosArrivesWhenTheChildLeavesAfterThreeSeconds,$C.EmergencyScreensInstrumentedTest#anSosArrivesWhenTheChildLeavesJustBeforeTheEnd,$C.EmergencyScreensInstrumentedTest#anSosArrivesWhenItsScreenIsRemoved,$C.EmergencyScreensInstrumentedTest#anSosArrivesUnderLock,$C.EmergencyScreensInstrumentedTest#anSosArrivesUnderARing,$C.EmergencyScreensInstrumentedTest#anSosArrivesUnderThePinScreen,$C.EmergencyScreensInstrumentedTest#cancelInTheNotificationStopsTheSos,$C.EmergencyScreensInstrumentedTest#cancelAtTheEndOfTheCountdownStillWins,$C.EmergencyScreensInstrumentedTest#unpairingDeletesASavedPress,$C.EmergencyScreensInstrumentedTest#aSavedPressIsSentWithoutItsCountdown,$C.EmergencyScreensInstrumentedTest#sosClosedByTheChildDoesNotComeBack,$C.EmergencyScreensInstrumentedTest#aCancelledCountdownSendsNothingAndDoesNotComeBack
if [ "${1:-}" = cancel ]; then
  rows=$C.EmergencyScreensInstrumentedTest#theNoticeStaysInThePanel,$C.EmergencyScreensInstrumentedTest#comingBackShowsTheSameCountdown,$C.EmergencyScreensInstrumentedTest#cancelInTheNotificationStopsTheSos
  mkdir -p shots
  adb shell am instrument -w -r -e class $rows com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner | grep "STATUS: cancel"
  adb shell ls -la /data/local/tmp/ | grep notice; adb pull /data/local/tmp/ shots/ | tail -1
fi
end=$((SECONDS + ${2:-3000})); n=0
while [ $SECONDS -lt $end ]; do
  n=$((n + 1)); rest=$(( (n % 2) * 5000 )); echo "ATTEMPT $n rest=$rest"
  adb shell settings delete secure enabled_accessibility_services > /dev/null
  adb shell am force-stop com.osratech.child; sleep 2; adb logcat -c
  adb shell am instrument -w -r -e restMs $rest -e class $rows com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner > out.txt 2>&1
  adb logcat -d -b main,system,events,crash -v time > log.txt
  grep -E '^OK|^Tests run|INSTRUMENTATION_FAILED|STATUS: (otherApp|covered|leftCountdown|sosArrived|cancel|comingBack)' out.txt
  awk '/STATUS: test=/{t=$0; sub(/.*test=/,"",t)} /STATUS_CODE: 0/{print "PASSED " t}' out.txt
  awk '/STATUS: test=/{t=$0; sub(/.*test=/,"",t)} /STATUS: stack=/{s=$0; sub(/.*stack=/,"",s)} /STATUS_CODE: -[0-9]/{print t "\t" s; s=""}' out.txt > failed.txt
  while IFS=$'\t' read -r t s; do
    echo "FAILED $t | $s" | cut -c1-1500
    echo "LOG BEGIN $n $t"
    awk -v r=" started: $t(" -v e=" finished: $t(" '{l[NR]=$0} index($0,r){b=NR} index($0,e){z=NR} END{if(!b)exit; if(!z)z=NR; for(i=b;i<=z;i++)print l[i]}' log.txt \
      | grep -E 'TestRunner|wm_(create|new_intent|restart|resume|pause|finish|on_create|on_resume|on_paused|task_removed)|am_(anr|crash|kill)|ActivityTaskManager|LockRecovery|Sos[A-Z]|cancelled from|OsraBlockTrace|AccessibilityMonitor|AndroidRuntime|FATAL' | cut -c1-300 | tail -200
    echo "LOG END $n $t"
  done < failed.txt
done
echo "ATTEMPTS $n"
