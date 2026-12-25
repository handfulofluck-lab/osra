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
python3 - "$1" <<'E'
import sys
which=sys.argv[1]
S='app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt'
L='app/src/main/java/com/familyshield/agent/enforcement/LockState.kt'
def sub(p,a,b):
    s=open(p).read(); assert s.count(a)==1,(a,s.count(a)); open(p,'w').write(s.replace(a,b))
A='app/src/main/java/com/familyshield/agent/sos/SosActivity.kt'
if which=='noend': sub('app/src/main/java/com/familyshield/agent/commands/DialerOpening.kt','PANEL_LIMIT_MS: Long = 10_000L','PANEL_LIMIT_MS: Long = 600_000L')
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
end=$((SECONDS + ${2:-3000})); n=0; max=999
E=$C.EmergencyScreensInstrumentedTest
rows=$E,$C.LockRecoveryInstrumentedTest,$C.SosEscapeInstrumentedTest
case "${1:-fix}" in
  hold*) rows=$E#anotherAppDuringTheCountdownGetsLock,$E#aBlockedAppDuringTheCountdownGetsItsBlockScreen,$E#aBlockedAppDuringTheCountdownDoesNotStopTheAlert,$E#aBlockHeldBackForTheCountdownComesByItself,$E#homeFromASentSosGetsLockAtOnce,$E#homeWhileTheAlertWaitsForTheNetwork,$E#homeAndStraightBackKeepsSosInFront,$E#aRemovedSosScreenComesBackOnce; max=12 ;;
  end*|noend) rows=$E#thePanelOverTheDialerHasAnEnd,$E#thePanelOverTheDialerHasAnEndWithoutUsageAccess; max=8; [ $1 = noend ] && max=2 ;;
  keepold*) x=1 ;;
  keepold*) x=1 ;;
  keepold*) x=1 ;;
  keepold*) x=1 ;;
  keep*) rows=$E#aRunningCallBehindThePanelHasNoEnd,$E#aRunningCallBehindThePanelKeepsLockAway,$E#thePanelOverTheDialerKeepsLockAway,$E#thePanelOverTheDialerKeepsLockAwayWithoutUsageAccess,$E#aLateReportOfLockDoesNotBringItOverTheDialer,$E#aSilentDialerBehindThePanelKeepsLockAway,$E#emergencyCallStaysInFront; max=10 ;;
  nohold) rows=$E#anotherAppDuringTheCountdownGetsLock,$E#aBlockedAppDuringTheCountdownGetsItsBlockScreen; max=4 ;;
  wait*) rows=$E#howLongThePanelHoldsTheWait; max=3 ;;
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
  panel*) rows=$E#aBlockedAppDoesNotCloseSosOpenedFromTheTile,$E#anAppFromThePanelBringsLockBackWithoutUsageAccess; max=6 ;;
  tile*) rows=$E#aBlockedAppDoesNotCloseSosOpenedFromTheTile; max=3 ;;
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
  if grep -qE 'am_anr.*osratech' log.txt || grep -q keyDispatching out.txt; then
    echo "OWN ANR"; grep -A3 -iE 'keyDispatching|INSTRUMENTATION_(FAILED|RESULT)' out.txt | cut -c1-300
    adb shell dumpsys activity lastanr | head -60 | cut -c1-240 | sed 's/^/LASTANR /'
    adb shell dumpsys dropbox --print data_app_anr | grep -vE '^ *$' | head -400 | cut -c1-200 | sed 's/^/DROP /'
    grep -E 'ActivityManager.*(ANR|Reason|CPU)|input_focus|InputDispatcher' log.txt | tail -60 | cut -c1-260 | sed 's/^/NEAR /'
  fi
  grep -E 'am_anr' log.txt | cut -c1-200 | sed 's/^/ANR /'
  grep -E '^OK|^Tests run|INSTRUMENTATION_FAILED|STATUS: (panelEnds|otherAlerts|sosBack|forced|appInCountdown|blockInCountdown|cancelAgain|sosOnLock|panelHolds|sosArrived|appFromPanel|callBehindPanel|callEnded|doubtEnds|panelOverDialer|measured|noEvents|homeInWait|panelInWait|afterDark|homeTimes|sosBack|otherApp|covered|leftCountdown)' out.txt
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
