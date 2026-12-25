#!/usr/bin/env bash
# Trial branch only, never merged: the SOS and dialer rows, over and over, on one emulator. $1 = fix, or without (the fix taken out).
set -u
case "${1:-fix}" in kill*)
  n=0; ok=0; while [ $SECONDS -lt 2700 ] && [ $n -lt 40 ]; do n=$((n+1)); if bash ../../scripts/check-unlock-after-kill.sh; then ok=$((ok+1)); fi; done; echo "KILLS $ok of $n"; exit 0 ;;
esac
case "${1:-fix}" in gradle*) exec python3 ../../scripts/run-e06-2004-rows.py ;; esac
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
python3 - "$1" <<'E'
import sys
which=sys.argv[1]
S='app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt'
L='app/src/main/java/com/familyshield/agent/enforcement/LockState.kt'
def sub(p,a,b):
    s=open(p).read(); assert s.count(a)==1,(a,s.count(a)); open(p,'w').write(s.replace(a,b))
A='app/src/main/java/com/familyshield/agent/sos/SosActivity.kt'
if which.startswith('nohold'): sub(A,'!resumed.isShowing && opening.canBeLeft(SystemClock.elapsedRealtime(), pending = false)','false')
if which.startswith('noanswer'): sub(L,'(lastReported == null || isDialer(lastReported))','(lastReported != null && isDialer(lastReported))')
if which=='nocall': sub(S,'if (inCall || calls.isRinging() || shadeAudioModeNormal() == false) return true','Unit')
E
[ $? = 0 ] || exit 1
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -G 64M
C=com.familyshield.agent.escape
end=$((SECONDS + ${2:-3000})); n=0; max=999; case ${1:-fix} in full*) max=1 ;; esac
E=$C.EmergencyScreensInstrumentedTest
rows=$E,$C.LockRecoveryInstrumentedTest,$C.SosEscapeInstrumentedTest
case "${1:-fix}" in
  net*) rows=$E#homeWhileTheAlertWaitsForTheNetwork; max=300 ;;
  order*) rows=$C.LockRecoveryInstrumentedTest#aLockGivenBeforeTheUnlockDoesNotLock,$C.LockRecoveryInstrumentedTest#anUnlockEndsALockThatWaits,$C.LockRecoveryInstrumentedTest#anUnlockEndsALockThatWaitedBeforeARestart,$C.LockRecoveryInstrumentedTest#aLockCommandWaitsForSos; max=60 ;;
  clear*) rows=$E#aParentsClearLeavesANewerCountdownAlone,$E#theNoticeStaysInThePanel,$E#cancelInTheNotificationStopsTheSos,$E#cancelAtTheEndOfTheCountdownStillWins; max=60 ;;
  hold*) rows=$E#anotherAppDuringTheCountdownGetsLock,$E#aBlockedAppDuringTheCountdownGetsItsBlockScreen,$E#cancellingAgainAndAgainIsNoWayAroundLock,$E#sosOnTheLockOverACountdownShowsTheSameCountdown,$E#anSosArrivesUnderLock,$E#comingBackShowsTheSameCountdown,$E#cancelInTheNotificationStopsTheSos,$E#aBlockedAppDuringTheCountdownDoesNotStopTheAlert,$E#anSosArrivesWhenTheChildLeavesAfterOneSecond; max=8 ;;
  cancel*) rows=$E#cancellingAgainAndAgainIsNoWayAroundLock,$E#aBlockedAppDuringTheCountdownGetsItsBlockScreen; max=8 ;;
  end*|noend) rows=$E#thePanelOverTheDialerHasAnEnd,$E#thePanelOverTheDialerHasAnEndWithoutUsageAccess; max=8 ;;
  nohold) rows=$E#anotherAppDuringTheCountdownGetsLock,$E#aBlockedAppDuringTheCountdownGetsItsBlockScreen,$E#cancellingAgainAndAgainIsNoWayAroundLock,$E#sosOnTheLockOverACountdownShowsTheSameCountdown; max=4 ;;
  calls*) max=60; rows=$E#emergencyCallStaysInFront,$E#callAParentStaysInFront,$E#emergencyCallFromTheLocationScreenStaysInFront,$E#anotherAppEndsTheWaitForTheDialer,$E#fiveTapsEndWithTheDialerInFront ;;
  near*) rows=$E#aSilentDialerBehindThePanelKeepsLockAway; max=60 ;;
  call*) rows=$E#aRunningCallBehindThePanelKeepsLockAway,$E#anAppFromThePanelBringsLockBackWithoutUsageAccess; max=60 ;;
  noanswer*) rows=$E#aSilentDialerBehindThePanelKeepsLockAway; max=6 ;;
  pair*) rows=$E#aRunningCallBehindThePanelKeepsLockAway,$E#aSilentDialerBehindThePanelKeepsLockAway; max=6 ;;
  nocall) rows=$E#aRunningCallBehindThePanelKeepsLockAway; max=6 ;;
  other*) rows=$E#anotherAppEndsTheWaitForTheDialer,$E#homeDuringTheWaitForTheDialerEndsWithLock; max=40 ;;
  old*|new*) rows=$E#thePanelOverTheDialerKeepsLockAwayWithoutUsageAccess; max=200 ;;
  nolate) rows=$E#aLateReportOfLockDoesNotBringItOverTheDialer; max=6 ;;
  limit*|nolook) rows=$E#thePanelOverTheDialerKeepsLockAway,$E#thePanelOverTheDialerKeepsLockAwayWithoutUsageAccess,$E#theDoubtWithoutUsageAccessEndsWithThePanel,$E#homeFromASentSosGetsLockAtOnce,$E#homeAndThePanelDuringTheWaitForTheDialerEndWithLock,$E#lockComesBackWhenAndroidSaysNothingAfterTheDialer,$E#aLateReportOfLockDoesNotBringItOverTheDialer,$E#anAppFromThePanelBringsLockBackWithoutUsageAccess,$E#aRunningCallBehindThePanelKeepsLockAway,$E#aSilentDialerBehindThePanelKeepsLockAway; max=8 ;;
  panel*) rows=$E#aBlockedAppDoesNotCloseSosOpenedFromTheTile,$E#anAppFromThePanelBringsLockBackWithoutUsageAccess,$E#theNoticeStaysInThePanel,$E#cancelInTheNotificationStopsTheSos; max=3 ;;
  early*) rows=$E#aBlockedAppInTheFirstTwoSecondsGetsItsBlockScreen,$E#aBlockHeldBackForTheCountdownComesByItself; max=6 ;;
  count*) rows=$E#homeFromASentSosGetsLockAtOnce,$E#homeAndThePanelDuringTheWaitForTheDialerEndWithLock,$E#anAppFromThePanelBringsLockBackWithoutUsageAccess,$E#homeRightAfterDarkGetsNoWait,$E#anotherAppRightAfterDarkGetsNoWait,$E#anotherAppDuringTheCountdownGetsLock,$E#aBlockedAppDuringTheCountdownGetsItsBlockScreen,$E#homeDuringTheWaitForTheDialerEndsWithLock,$E#cancellingAgainAndAgainIsNoWayAroundLock; max=99 ;;
  late*) rows=$E#aLateReportOfLockDoesNotBringItOverTheDialer,$E#aRunningCallBehindThePanelHasNoEnd,$E#thePanelOverTheDialerHasAnEndWithoutUsageAccess; max=40 ;;
  side*) rows=$C.BlockEscapeInstrumentedTest#ab01_blockScreenStaysAwayWhileSosIsOpening,$C.BlockEscapeInstrumentedTest#ab01_homeOverTheBlockScreenBringsItBackOnceAsOneAttempt,$C.SosEscapeInstrumentedTest#aq01_sosCountdownCanBeCanceledAndResistsFastPocketDialTaps; max=10 ;;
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
  grep -E 'am_anr|is not responding|ANR in|Input dispatching timed out|keyDispatchingTimedOut|OsraMainThread' log.txt | grep -v 'OsraMainThread.*watching' | cut -c1-300 | tail -150 | sed 's/^/ANR /'
  if grep -qE 'INSTRUMENTATION_RESULT: (short|long)Msg|INSTRUMENTATION_FAILED|INSTRUMENTATION_ABORTED' out.txt; then
    echo "ENDED EARLY $n"; grep -E 'Msg=|INSTRUMENTATION_(FAILED|ABORTED)|STATUS: test=' out.txt | tail -5
    echo "LOG BEGIN $n ended"; tail -2500 log.txt | cut -c1-300; echo "LOG END $n ended"
  fi
  grep -E '^OK|^Tests run|INSTRUMENTATION_FAILED|STATUS: (otherAlerts|sosBack|forced|appInCountdown|blockInCountdown|cancelAgain|sosOnLock|comingBack|cancel|sosArrived|appFromPanel|callBehindPanel|callEnded|doubtEnds|panelOverDialer|measured|noEvents|homeInWait|panelInWait|noticeWait|firstTwoSeconds|afterDark|homeTimes|sosBack|otherApp|covered|leftCountdown)' out.txt
  case $1 in noanswer*) true ;; *) false ;; esac && grep -E "Lock starts|the dialer is" log.txt | awk 'NR>0' | cut -c1-330 | tail -60
  awk '/STATUS: test=/{t=$0; sub(/.*test=/,"",t)} /STATUS_CODE: 0/{print "PASSED " t}' out.txt
  awk '/STATUS: test=/{t=$0; sub(/.*test=/,"",t)} /STATUS: stack=/{s=$0; sub(/.*stack=/,"",s)} /STATUS_CODE: -[0-9]/{print t "\t" s; s=""}' out.txt > failed.txt
  while IFS=$'\t' read -r t s; do
    echo "FAILED $t | $s" | cut -c1-1500
    echo "LOG BEGIN $n $t"
    awk -v r=" started: $t(" -v e=" finished: $t(" '{l[NR]=$0} index($0,r){b=NR} index($0,e){z=NR} END{if(!b)exit; if(!z)z=NR; for(i=b;i<=z;i++)print l[i]}' log.txt \
      | grep -E 'TestRunner|wm_(create|new_intent|restart|resume|pause|finish|on_create|on_resume|on_paused|task_removed)|am_(anr|crash|kill)|ActivityTaskManager|LockRecovery|OsraBlockTrace|AccessibilityMonitor|AndroidRuntime|FATAL' | cut -c1-300 | tail -200
    echo "LOG END $n $t"
  done < failed.txt
done
echo "ATTEMPTS $n"
