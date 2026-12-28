set -x
P=com.osratech.child; Q=com.familyshield.agent.escape
adb shell settings put global hide_error_dialogs 1
./gradlew :app:installPlayDebug :app:installPlayDebugAndroidTest --console=plain || exit 1
sleep 20
adb shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS
adb shell mkdir -p /sdcard/Download/shots
adb shell am instrument -w -e class $Q.PinOpenShotsTest $P.test/androidx.test.runner.AndroidJUnitRunner | tee out.txt
adb logcat -c
adb shell am instrument -w -e class $Q.PinOpenInstrumentedTest $P.test/androidx.test.runner.AndroidJUnitRunner | tee out2.txt
adb pull /sdcard/Download/shots shots
adb logcat -d > shots/logcat.txt; cp out.txt out2.txt shots/
grep -q "^OK (" out.txt && grep -q "^OK (" out2.txt
