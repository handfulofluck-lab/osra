cd apps/child-android; mkdir -p shots
./gradlew :app:installPlayDebug :app:installPlayDebugAndroidTest --console=plain || exit 1
INS=$(adb shell pm list instrumentation | grep com.osratech.child | sed -E 's/instrumentation:([^ ]+) .*/\1/' | head -1 | tr -d '\r'); E=com.familyshield.agent.escape
if [ "$1" = shots ]; then
  adb shell settings put global hide_error_dialogs 1; sleep 60
  adb shell pm grant com.osratech.child android.permission.POST_NOTIFICATIONS
  adb shell am instrument -w -e class $E.SosWordsShotsTest $INS | tee shots/out.txt
  adb shell locksettings clear --old 1234
else
  adb shell settings put global hide_error_dialogs 1
  for i in $(seq 1 10); do
    adb shell am instrument -w -e class $E.SosNotSentInstrumentedTest,$E.SosEscapeInstrumentedTest $INS > shots/run$i.txt
    grep -E "^OK|^Tests run|AssertionError" shots/run$i.txt | sort -u | sed "s/^/RUN $i /"
    adb logcat -d -s PROBE | grep PROBE; adb logcat -c
  done
fi
adb pull /sdcard/Download/shots shots; exit 0
