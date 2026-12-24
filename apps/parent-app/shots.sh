#!/bin/bash
# Throwaway, never merged.
PKG=com.osratech.parent; mkdir -p shots
adb install -r build/app/outputs/flutter-apk/app-debug.apk || exit 1
adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS
adb shell settings put global hide_error_dialogs 1
adb shell wm size 720x1280; adb shell wm density 360
sleep 10; adb shell input keyevent KEYCODE_WAKEUP; adb shell wm dismiss-keyguard
adb logcat -c
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
shot(){ adb exec-out screencap -p > "shots/$1.png"; }
for n in en-sos en-removal en-both en-late ar-sos ar-removal ar-both ar-late en-offline en-opened en-signedout; do
  ok=0; for i in $(seq 150); do adb logcat -d -s flutter | grep -q "SHOT $n" && { ok=1; break; }; sleep 1; done
  [ $ok = 1 ] || { echo "no $n"; adb logcat -d -s flutter | tail -60; shot "fail-$n"; exit 1; }
  adb shell dumpsys notification --noredact > "shots/$n.txt"
  echo "== $n rows:"; grep -E "NotificationRecord\(.*$PKG|^ *(android.title|android.text|mLastAudiblyAlertedMs|lastAudiblyAlertedMs)" "shots/$n.txt" | head -20
  adb shell cmd statusbar expand-notifications; sleep 3; shot "$n-shade"
  adb shell uiautomator dump /sdcard/w.xml >/dev/null; adb shell cat /sdcard/w.xml > "shots/$n.xml"
  adb shell cmd statusbar collapse; sleep 2
done
adb logcat -d -s flutter | grep -E "RUN|Error|Exception"
