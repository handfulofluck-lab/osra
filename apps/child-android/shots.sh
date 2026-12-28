P=com.osratech.child; Q=com.familyshield.agent.escape
S=app/src/main/java/com/familyshield/agent; K=:app:connectedPlayDebugAndroidTest
mkdir -p shots; R=shots/result.txt
adb shell settings put global hide_error_dialogs 1
row() { adb shell settings delete secure enabled_accessibility_services; adb shell settings put secure accessibility_enabled 0; sleep 3; adb shell am instrument -w -e class "$1" $P.test/androidx.test.runner.AndroidJUnitRunner; }
if [ "$PART" = pics ]; then
  set -x
  ./gradlew :app:installPlayDebug :app:installPlayDebugAndroidTest --console=plain || exit 1
  sleep 20; adb shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS
  adb shell mkdir -p /sdcard/Download/shots
  row $Q.PinOpenShotsTest | tee out.txt
  row $Q.PinOpenInstrumentedTest | tee out2.txt
  row $Q.PinOpenInstrumentedTest | tee out3.txt
  adb pull /sdcard/Download/shots shots; cp out*.txt shots/
  grep -q "^OK (" out.txt && grep -q "^OK (" out2.txt && grep -q "^OK (" out3.txt; exit $?
fi
# name | file | python replacement a -> b | test
mut() { # name file a b test
  git checkout -q -- $S
  python3 - "$S/$2" "$3" "$4" <<'E' || { echo "$1: NOT APPLIED" | tee -a $R; return; }
import sys
f,a,b=sys.argv[1:]; s=open(f,encoding='utf-8').read(); assert s.count(a)==1,s.count(a); open(f,'w',encoding='utf-8').write(s.replace(a,b))
E
  if [ "$PART" = unit ]; then
    ./gradlew :app:testPlayDebugUnitTest --tests "*PinOpeningTest" --tests "*PinReportsTest" --tests "*PinOpenTimeTest" --console=plain > o.txt 2>&1 && x=GREEN || x=RED
    grep -q "^e: " o.txt && x="DOES NOT COMPILE"
    echo "$1: $x $(grep -c ' FAILED$' o.txt)" | tee -a $R; grep " FAILED$" o.txt | tee -a $R
  else
    ./gradlew :app:installPlayDebug :app:installPlayDebugAndroidTest --console=plain > o.txt 2>&1 || { echo "$1: DOES NOT COMPILE" | tee -a $R; grep "^e: " o.txt; return; }
    row "$Q.PinOpenInstrumentedTest#$5" > o.txt; grep -q "^OK (" o.txt && x=GREEN || x=RED
    echo "$1: $x" | tee -a $R; sed -n '/^Error in/,/^$/p' o.txt | cut -c1-300 | head -12 | tee -a $R
  fi
}
if [ "$PART" = mutants ]; then
  A=rightPinOpensAfterTheTapAndLockComesBackByItself
  for t in $A leavingThePageWithoutAChoiceKeepsThePhoneLocked wrongPinAndBackLeadToTheClosedScreen lockWaitsBehindAnOpenSos; do
    mut "none, $t" commands/PinOpening.kt 'What the opening does to the phone.' 'What it does.' $t
  done
  mut "grace is given" security/TamperGuardActivity.kt 'if (onPinVerified()) return@setOnClickListener' 'if (onPinVerified()) { TamperState.grantGrace(applicationContext, System.currentTimeMillis() + 120_000L); return@setOnClickListener }' $A
  mut "nobody asks for the end" services/AccessibilityMonitorService.kt 'commands.pinOpening.lockIfOver()' 'Unit' $A
  mut "the page survives Home" security/LockPinActivity.kt 'if (!isChangingConfigurations) finish()' '' leavingThePageWithoutAChoiceKeepsThePhoneLocked
  mut "Back goes Home" security/TamperGuardActivity.kt 'if (lockGate) {' 'if (false) {' wrongPinAndBackLeadToTheClosedScreen
  mut "Lock jumps over SOS" commands/CommandDispatcher.kt 'if (AccessibilityMonitorService.checkLockSoon()) return
        val inCall' 'context.startActivity(Intent(context, LockActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED)); if (true) return
        val inCall' lockWaitsBehindAnOpenSos
else
  mut "none" commands/PinOpening.kt 'What the opening does to the phone.' 'What it does.'
  mut "suppression stays" commands/PinOpening.kt '        endBedtimePass(endedBedtime)
' ''
  mut "earlier opening lost" commands/PinOpening.kt '|| earlier?.lock == true' ''
  mut "null rules mean no bedtime" commands/PinOpening.kt 'if (cached == null) endedBedtime else' 'if (cached == null) null else'
  mut "opens before storing" commands/PinOpening.kt '        val report = PinOpenStore.Report(id, at, boot, openMinutes = choice.minutes)' '        phone.endLock(); val report = PinOpenStore.Report(id, at, boot, openMinutes = choice.minutes)'
  mut "no early end" commands/PinOpening.kt '!early && ' ''
  mut "kept refusals settle" commands/PinReports.kt 'status in 400..499 && status !in KEPT' 'status in 400..499'
  mut "refusals never settle" commands/PinReports.kt '|| (status in 400..499 && status !in KEPT)' ''
  mut "goes on after a refusal" commands/PinReports.kt 'if (!isSettled(status)) return@withLock' 'if (!isSettled(status)) continue'
  mut "end report holds too" commands/PinReports.kt '.any { it.isUnlock }' '.any()'
fi
git checkout -q -- $S; cat $R
! grep -q "NOT APPLIED\|COMPILE" $R
