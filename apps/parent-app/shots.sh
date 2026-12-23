#!/bin/bash
# Throwaway, never merged.
PKG=com.osratech.parent; mkdir -p shots
adb install -r build/app/outputs/flutter-apk/app-debug.apk || exit 1
adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS
adb shell settings put global hide_error_dialogs 1
adb shell cmd alarm set-timezone America/New_York || true
adb shell wm size 720x1280; adb shell wm density 360; adb shell settings put system font_scale $1
sleep 10; adb shell input keyevent KEYCODE_WAKEUP; adb shell wm dismiss-keyguard
adb shell date; adb logcat -c
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
shot(){ adb exec-out screencap -p > "shots/$1.png"; }
for n in en-received en-undated ar-received ar-undated; do
  ok=0; for i in $(seq 120); do adb logcat -d -s flutter | grep -q "SHOT $n" && { ok=1; break; }; sleep 1; done
  [ $ok = 1 ] || { echo "no $n"; adb logcat -d -s flutter | tail -60; shot "fail-$n"; exit 1; }
  sleep 2; shot "$n-banner"; sleep 7; shot "$n-detail"
  sleep 6; adb shell cmd statusbar expand-notifications; sleep 3; shot "$n-shade"
  adb shell uiautomator dump /sdcard/w.xml >/dev/null; adb shell cat /sdcard/w.xml > w.xml
  python3 - > tap.txt <<'PY'
import re
x=open("w.xml").read()
b=[tuple(map(int,m)) for m in re.findall(r'<node[^>]*content-desc="Expand"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',x)]
b.sort(key=lambda r:r[1])
print(*(((b[0][0]+b[0][2])//2,(b[0][1]+b[0][3])//2) if b else ()))
PY
  echo "$n expand at $(cat tap.txt)"; [ -s tap.txt ] && [ -n "$(tr -d ' \n' < tap.txt)" ] && adb shell input tap $(cat tap.txt); sleep 2; shot "$n-open"
  adb shell cmd statusbar collapse; sleep 2
done
adb logcat -d -s flutter | tail -40
