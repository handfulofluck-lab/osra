cd apps/child-android; ./gradlew :app:installPlayDebug :app:installPlayDebugAndroidTest --console=plain || exit 1
INS=$(adb shell pm list instrumentation | grep com.osratech.child | sed -E 's/instrumentation:([^ ]+) .*/\1/' | head -1 | tr -d '\r'); echo "INS $INS"
for i in 1 2 3 4 5; do adb logcat -c; adb shell am instrument -w -e class com.familyshield.agent.escape.SosEscapeInstrumentedTest#aq01_sosCountdownCanBeCanceledAndResistsFastPocketDialTaps $INS | grep -E "^OK|AssertionError|FAILURES|Exception" | head -2 | sed "s/^/RUN $i /"; adb logcat -d -s PROBE | sed "s/^/RUN $i /"; done
