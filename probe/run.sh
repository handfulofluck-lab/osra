cd apps/child-android; mkdir -p shots
adb logcat -G 16M
for i in 1 2 3; do
  adb logcat -b all -c
  timeout 780 ./gradlew :app:connectedPlayDebugAndroidTest --console=plain > shots/run$i.out 2>&1; echo "RUN $i exit $?"
  adb logcat -b all -d -v threadtime > shots/run$i.log
  grep -E "FAILED|AssertionError" shots/run$i.out | sort -u | cut -c1-240
  gzip -f shots/run$i.log
done
exit 0
