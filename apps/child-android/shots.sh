set -x
P=com.osratech.child
./gradlew :app:installPlayDebug :app:installPlayDebugAndroidTest --console=plain || exit 1
for x in ACCESS_FINE_LOCATION POST_NOTIFICATIONS; do adb shell pm revoke $P android.permission.$x; done
for x in ACCESS_COARSE_LOCATION ACCESS_BACKGROUND_LOCATION; do adb shell pm grant $P android.permission.$x; done
adb shell mkdir -p /sdcard/Download/shots
adb shell am instrument -w -e class com.familyshield.agent.escape.PlayPointsShotsTest $P.test/androidx.test.runner.AndroidJUnitRunner | tee out.txt
adb shell dumpsys package $P | grep "LOCATION\|POST_NOTIF"
adb pull /sdcard/Download/shots shots
grep -q "^OK (" out.txt
