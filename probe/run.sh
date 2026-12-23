cd apps/child-android; mkdir -p shots
./gradlew :app:installPlayDebug :app:installPlayDebugAndroidTest --console=plain || exit 1
INS=$(adb shell pm list instrumentation | grep com.osratech.child | sed -E 's/instrumentation:([^ ]+) .*/\1/' | head -1 | tr -d '\r'); E=com.familyshield.agent.escape
if [ "$1" = shots ]; then
  adb shell pm grant com.osratech.child android.permission.POST_NOTIFICATIONS
  adb shell am instrument -w -e class $E.SosWordsShotsTest $INS | tee shots/out.txt
  adb shell locksettings clear --old 1234
else
  for i in $(seq 1 7); do
    ./gradlew :app:connectedPlayDebugAndroidTest --console=plain -Pandroid.testInstrumentationRunnerArguments.class=$E.RingEscapeInstrumentedTest,$E.SosEscapeInstrumentedTest > shots/run$i.txt 2>&1; echo "RUN $i exit $?"
    grep -E "FAILED|AssertionError|Exception:" shots/run$i.txt | sort -u | cut -c1-200
    adb logcat -d -s PROBE | grep PROBE; adb logcat -c
  done
fi
adb pull /sdcard/Download/shots shots; exit 0
