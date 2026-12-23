#!/bin/bash
# Throwaway, never merged.
PKG=com.osratech.parent; mkdir -p shots
adb install -r build/app/outputs/flutter-apk/app-debug.apk || exit 1
adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS
adb shell settings put global hide_error_dialogs 1
adb shell cmd alarm set-timezone America/New_York || true
adb shell wm size 720x1280; adb shell wm density 360; adb shell settings put system font_scale 2.0
sleep 10; adb shell input keyevent KEYCODE_WAKEUP; adb shell wm dismiss-keyguard
adb shell date; adb logcat -c
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
shot(){ adb exec-out screencap -p > "shots/$1.png"; }
for n in en-today en-yesterday ar-today ar-yesterday; do
  ok=0; for i in $(seq 120); do adb logcat -d -s flutter | grep -q "SHOT $n" && { ok=1; break; }; sleep 1; done
  [ $ok = 1 ] || { echo "no $n"; adb logcat -d -s flutter | tail -60; shot "fail-$n"; exit 1; }
  sleep 2; shot "$n-banner"
  adb shell cmd statusbar expand-notifications; sleep 3; shot "$n-shade"
  adb shell cmd statusbar collapse; sleep 7
  for p in 1 2 3; do shot "$n-detail-$p"; adb shell input swipe 360 1000 360 400 600; sleep 1; done
done
adb logcat -d -s flutter | tail -40
