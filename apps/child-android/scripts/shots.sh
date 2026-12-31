#!/usr/bin/env bash
# Throwaway (verify/2021-joined-shots, never merged).
set -uo pipefail
PKG=com.osratech.child
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain || exit 1
adb install -t app/build/outputs/apk/play/debug/app-play-debug.apk || exit 1
adb install -t app/build/outputs/apk/androidTest/play/debug/app-play-debug-androidTest.apk || exit 1
adb shell pm revoke $PKG android.permission.POST_NOTIFICATIONS
out="$(adb shell am instrument -w -e class com.familyshield.agent.escape.JoinedShotsTest $PKG.test/androidx.test.runner.AndroidJUnitRunner | tr -d '\r')"
echo "$out"
adb pull /sdcard/Download/shots shots
grep -q '^OK (1 test)$' <<<"$out"
