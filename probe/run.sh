cd apps/child-android; mkdir -p shots; E=com.familyshield.agent.escape
adb logcat -G 16M
for i in $(seq 1 10); do
  adb logcat -b all -c
  ./gradlew :app:connectedPlayDebugAndroidTest --console=plain -Pandroid.testInstrumentationRunnerArguments.class=$E.RingEscapeInstrumentedTest,$E.SosEscapeInstrumentedTest > shots/run$i.out 2>&1; echo "RUN $i exit $?"
  adb logcat -b all -d -v threadtime > shots/run$i.log
  grep -E "AssertionError|Exception:" shots/run$i.out | sort -u | cut -c1-200
  grep PROBE shots/run$i.log | cut -c1-240
  gzip -f shots/run$i.log
done
exit 0
