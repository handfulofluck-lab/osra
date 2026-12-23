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
end=$((SECONDS + 1500))
n=0
while [ $SECONDS -lt $end ]; do
  n=$((n + 1))
  echo "ATTEMPT $n"
  adb shell am instrument -w -r -e class "$rows" com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner > out.txt 2>&1
  grep -E 'STATUS: (test|passOrder)=|STATUS_CODE: (0|-[0-9])|blockOrder=|^OK|^Tests run|INSTRUMENTATION_FAILED|crash' out.txt | awk '!seen[$0]++ || /STATUS_CODE/'
done
echo "ATTEMPTS $n"
