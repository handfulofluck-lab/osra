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
if [ "${1:-fix}" = nolook ]; then
  python3 - <<'E'
p='app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt'
s=open(p).read()
a='                main.postDelayed(dialerCheck, remainingMs)\n'
assert s.count(a)==1
open(p,'w').write(s.replace(a,''))
E
fi
if [ "${1:-fix}" = nolate ]; then
  grep -q 'it != ownPackage && it != "com.android.systemui"' app/src/main/java/com/familyshield/agent/enforcement/LockState.kt || exit 1
  sed -i 's/it != ownPackage \&\& it != "com.android.systemui"/it != "com.android.systemui"/' app/src/main/java/com/familyshield/agent/enforcement/LockState.kt
fi
if [ "${1:-fix}" = nosoon ]; then
  python3 - <<'E'
p='app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt'
s=open(p).read()
a='        main.postDelayed(lookAfterRaise, BlockRaisePolicy.LOOK_AFTER_RAISE_MS)\n'
assert s.count(a)==1
open(p,'w').write(s.replace(a,''))
E
  [ $? = 0 ] || exit 1
fi
case "${1:-fix}" in noagain*|nosoon) sed -i 's/MAX_LOOKS: Int = 8/MAX_LOOKS: Int = 1/' app/src/main/java/com/familyshield/agent/enforcement/BlockRaisePolicy.kt; grep -q 'MAX_LOOKS: Int = 1' app/src/main/java/com/familyshield/agent/enforcement/BlockRaisePolicy.kt || exit 1 ;; esac
case "${1:-fix}" in ev*) python3 ../../scripts/arm-event.py || exit 1 ;; esac
case "${1:-fix}" in fast*|soonfast*|sh*|noagain*)
  sed -i 's/MAX_FALLBACK_WAITS: Int = 6/MAX_FALLBACK_WAITS: Int = 1/' app/src/main/java/com/familyshield/agent/enforcement/BlockRaisePolicy.kt
  grep -q 'MAX_FALLBACK_WAITS: Int = 1$' app/src/main/java/com/familyshield/agent/enforcement/BlockRaisePolicy.kt || exit 1 ;;
esac
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -G 64M
C=com.familyshield.agent.escape
end=$((SECONDS + ${2:-3000})); n=0; max=999
E=$C.EmergencyScreensInstrumentedTest
rows=$E,$C.LockRecoveryInstrumentedTest,$C.SosEscapeInstrumentedTest
case "${1:-fix}" in
  calls*) max=60; rows=$E#emergencyCallStaysInFront,$E#callAParentStaysInFront,$E#emergencyCallFromTheLocationScreenStaysInFront,$E#anotherAppEndsTheWaitForTheDialer,$E#fiveTapsEndWithTheDialerInFront ;;
  other*) rows=$E#anotherAppEndsTheWaitForTheDialer,$E#homeDuringTheWaitForTheDialerEndsWithLock; max=40 ;;
  soon*|nosoon) rows=$C.BlockEscapeInstrumentedTest#ab01_blockedAppOpenedRightAfterTheBlockScreenIsBlockedAgain; max=30; [ $1 = nosoon ] && max=4 ;;
  noagain*) rows=$C.BlockEscapeInstrumentedTest#ab01_blockedAppOpenedRightAfterTheBlockScreenIsBlockedAgain; max=30 ;;
  evgap*|shgap*) B=$C.BlockEscapeInstrumentedTest; rows=$B#ab01_blockedAppOpenedAgainBeforeTheBlockScreenIsGoneAtOnce,$B#ab01_blockedAppOpenedRightAfterTheBlockScreenIsBlockedAgain; max=25 ;;
  evside*|shside*) B=$C.BlockEscapeInstrumentedTest; rows=$B#ab01_blockedAppOpenedAgainAfterALateCheckIsCoveredAtOnce,$B#ab01_homeOverTheBlockScreenBringsItBackOnceAsOneAttempt,$B#ab01_e03_recentsReopenOfBlockedAppShowsBlockActivity; max=25 ;;
  again*|fast*) B=$C.BlockEscapeInstrumentedTest; rows=$B#ab01_blockedAppOpenedAgainBeforeTheBlockScreenIsGoneAtOnce,$B#ab01_blockedAppOpenedAgainAfterALateCheckIsCoveredAtOnce,$B#ab01_homeOverTheBlockScreenBringsItBackOnceAsOneAttempt,$B#ab01_e03_recentsReopenOfBlockedAppShowsBlockActivity; max=12 ;;
  nolate) rows=$E#aLateReportOfLockDoesNotBringItOverTheDialer; max=6 ;;
  limit*|nolook) rows=$E#thePanelOverTheDialerKeepsLockAway,$E#thePanelOverTheDialerKeepsLockAwayWithoutUsageAccess,$E#theDoubtWithoutUsageAccessEndsWithThePanel,$E#homeFromASentSosGetsLockAtOnce,$E#homeAndThePanelDuringTheWaitForTheDialerEndWithLock,$E#lockComesBackWhenAndroidSaysNothingAfterTheDialer,$E#aLateReportOfLockDoesNotBringItOverTheDialer,$E#anAppFromThePanelBringsLockBackWithoutUsageAccess,$E#aRunningCallBehindThePanelKeepsLockAway; max=20 ;;
  panel*) rows=$E#homeDuringTheWaitForTheDialerEndsWithLock,$E#homeAndThePanelDuringTheWaitForTheDialerEndWithLock,$E#thePanelDuringTheWaitForTheDialerEndsWithLock; max=40 ;;
  home*) rows=$E#homeRightAfterDarkGetsNoWait,$E#homeFromASentSosGetsLockAtOnce,$E#homeWhileTheAlertWaitsForTheNetwork,$E#homeAndStraightBackKeepsSosInFront,$E#aSentSosIsBackAfterTheScreenWasOff; max=40 ;;
  wake*) rows=$E#lockIsInFrontWhenTheScreenIsSwitchedOnAgain,$E#lockIsInFrontAfterDarkWithAnotherAppBehindIt,$E#lockIsInFrontAfterDarkWhenSosWasClosed,$E#lockComesWhenSosIsNotBackAfterDark,$E#homeRightAfterDarkGetsNoWait,$E#anotherAppRightAfterDarkGetsNoWait; max=24 ;;
  dark*) rows=$C.LockRecoveryInstrumentedTest#theSosArrivesWithADarkScreen,$C.LockRecoveryInstrumentedTest#theScreenStaysDarkRightAfterTheCountdown,$E#aBlockedAppDoesNotCloseSosOpenedFromTheTile; max=24 ;;
  aq01*) rows=$C.RingEdgeEscapeInstrumentedTest,$C.RingEscapeInstrumentedTest,$C.SosEscapeInstrumentedTest; max=12 ;;
esac
while [ $SECONDS -lt $end ] && [ $n -lt $max ]; do
  n=$((n + 1)); rest=$(( (n % 2) * 5000 )); echo "ATTEMPT $n rest=$rest"
  adb shell settings delete secure enabled_accessibility_services > /dev/null
  adb shell am force-stop com.osratech.child; sleep 2; adb logcat -G 16M; adb logcat -c
  if [ "${rows#*#}" = "$rows" ]; then # whole classes: a fresh install every round
    adb uninstall com.osratech.child.test > /dev/null; adb uninstall com.osratech.child > /dev/null
    adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" > /dev/null || exit 1
    adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" > /dev/null || exit 1
  fi
  adb shell am instrument -w -r -e restMs $rest -e class $rows com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner > out.txt 2>&1
  adb logcat -d -b main,system,events,crash -v time > log.txt
  grep -B12 -A3 'block screen closes' log.txt | cut -c1-220 | sed 's/^/CLOSES /' | tail -80
  echo "LOOKS $(for k in 1 2 3 4 5 6 7 8; do echo "look$k=$(grep OsraBlockTrace log.txt | grep -c "in front, look $k *$")"; done | xargs)"
  T='OsraBlockTrace'; echo "COUNTS raise=$(grep "$T" log.txt | grep -cE ': raise *$') again=$(grep "$T" log.txt | grep -c ': raise again') landed=$(grep "$T" log.txt | grep -c 'landed=true') landedVisible=$(grep "$T" log.txt | grep -c 'landed=true visible=true') old=$(grep "$T" log.txt | grep -c 'landed=false')"
  grep -E 'am_anr' log.txt | cut -c1-200 | sed 's/^/ANR /'
  grep -E '^OK|^Tests run|INSTRUMENTATION_FAILED|STATUS: (openedRightAfter|gap|openedInTheGap|gap|openedAgain|againCovered|lateCheck|forced|appFromPanel|callBehindPanel|callEnded|doubtEnds|panelOverDialer|measured|noEvents|homeInWait|panelInWait|afterDark|homeTimes|sosBack|otherApp|covered|leftCountdown)' out.txt
  awk '/STATUS: test=/{t=$0; sub(/.*test=/,"",t)} /STATUS_CODE: 0/{print "PASSED " t}' out.txt
  awk '/STATUS: test=/{t=$0; sub(/.*test=/,"",t)} /STATUS: stack=/{s=$0; sub(/.*stack=/,"",s)} /STATUS_CODE: -[0-9]/{print t "\t" s; s=""}' out.txt > failed.txt
  while IFS=$'\t' read -r t s; do
    echo "FAILED $t | $s" | cut -c1-1500
    echo "LOG BEGIN $n $t"
    awk -v r=" started: $t(" -v e=" finished: $t(" '{l[NR]=$0} index($0,r){b=NR} index($0,e){z=NR} END{if(!b)exit; if(!z)z=NR; for(i=b;i<=z;i++)print l[i]}' log.txt \
      | grep -E 'TestRunner|wm_(create|new_intent|restart|resume|pause|finish|on_create|on_resume|on_paused|task_removed)|am_(anr|crash|kill)|ActivityTaskManager|LockRecovery|OsraBlockTrace|AccessibilityMonitor|Focus entering|AndroidRuntime|FATAL' | cut -c1-300 | tail -200
    echo "LOG END $n $t"
  done < failed.txt
done
echo "ATTEMPTS $n"
