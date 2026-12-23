#!/usr/bin/env bash
# Repeat branch only, never merged (#1879): repeat the AB01/AB05 rows in one emulator and print every attempt.
set -u
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
p=com.familyshield.agent.escape
rows="$p.BlockEscapeInstrumentedTest#ab01_launcherLaunchOfBlockedAppShowsBlockActivity"
rows="$rows,$p.BlockEscapeInstrumentedTest#ab01_e03_recentsReopenOfBlockedAppShowsBlockActivity"
rows="$rows,$p.CrossGateEscapeInstrumentedTest#ab05_afterLockDismissedBlockedAppReopenedFromRecentsStillShowsBlock"
rows="$rows,$p.CrossGateEscapeInstrumentedTest#ab05_afterRingDismissedBlockedAppReopenedFromRecentsStillShowsBlock"
rows="$rows,$p.OfflineAndBatteryEscapeInstrumentedTest#ao01_offlineWifiAndDataDisabledKeepLockAndBlockEnforced"
rows="$rows,$p.DeveloperOptionsEscapeInstrumentedTest#as11_dontKeepActivitiesAndForceResizableKeepBlockEnforced"
rows="$rows,$p.BlockEscapeInstrumentedTest#ab01_homeOverTheBlockScreenBringsItBackOnceAsOneAttempt"
rows="$rows,$p.BlockEscapeInstrumentedTest#ab01_blockedAppBackWhileNoWindowIsNamedIsCoveredAgain"
# Ahmed's readiness check (osra-security#186): once, before any counted row, reported, and it closes nothing.
ready=no
for _ in $(seq 1 60); do
  focus=$(adb shell dumpsys window displays | grep -m1 mCurrentFocus)
  boot=$(adb shell getprop sys.boot_completed | tr -d '\r')
  case "$focus" in *"Not Responding"*|*"Application Error"*) echo "READY no: a system dialog is open"; exit 1;; esac
  if [ "$boot" = 1 ] && echo "$focus" | grep -qi launcher; then ready=yes; break; fi
  sleep 2
done
echo "READY $ready"
[ $ready = yes ] || exit 1
end=$((SECONDS + 3900))
n=0
bad=0
while [ $SECONDS -lt $end ]; do
  n=$((n + 1))
  echo "ATTEMPT $n"
  # am instrument force-stops the app. The service only binds again if the setting really changes.
  adb shell settings delete secure enabled_accessibility_services > /dev/null
  adb shell settings put secure accessibility_enabled 0
  adb shell am force-stop com.osratech.child
  sleep 2
  adb shell am instrument -w -r -e class "$rows" com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner > out.txt 2>&1
  grep -E 'STATUS: (test|passOrder|stack|forced|lateReturn)=|STATUS_CODE: (0|-[0-9])|blockOrder=|^OK|^Tests run|INSTRUMENTATION_FAILED|crash' out.txt | awk '!seen[$0]++ || /STATUS_CODE/'
  if grep -q 'Tests run: 8,  Failures: 8' out.txt; then bad=$((bad + 1)); else bad=0; fi
  if [ $bad -ge 3 ]; then echo "STOPPED: three attempts in a row failed every row, so the setup is broken"; break; fi
done
echo "ATTEMPTS $n"
