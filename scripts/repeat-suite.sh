#!/usr/bin/env bash
# Repeat branch only, never merged (#741 AQ01): the whole suite, over and over, with the order of screens of every row that fails.
set -u
./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" || exit 1
adb logcat -G 64M
end=$((SECONDS + 3900))
n=0
while [ $SECONDS -lt $end ]; do
  n=$((n + 1))
  echo "ATTEMPT $n"
  adb shell settings delete secure enabled_accessibility_services > /dev/null
  adb shell settings put secure accessibility_enabled 0
  adb shell am force-stop com.osratech.child
  sleep 2
  adb logcat -c
  adb shell am instrument -w -r com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner > out.txt 2>&1
  adb logcat -d -b main,system,events,crash -v time > log.txt
  grep -E '^OK|^Tests run|INSTRUMENTATION_FAILED|INSTRUMENTATION_CODE' out.txt
  awk '/STATUS: test=/{t=$0; sub(/.*test=/,"",t)} /STATUS: stack=/{s=$0; sub(/.*stack=/,"",s)} /STATUS_CODE: -[0-9]/{print t "\t" s; s=""}' out.txt > failed.txt
  while IFS=$'\t' read -r t s; do
    echo "FAILED $t | $s" | cut -c1-3000
    echo "LOG BEGIN $n $t"
    awk -v r=" started: $t(" -v e=" finished: $t(" '{l[NR]=$0} index($0,r){b=NR} index($0,e){z=NR} END{if(!b)exit; if(!z)z=NR; s=b-600; if(s<1)s=1; for(i=s;i<=z;i++)print l[i]}' log.txt \
      | grep -E 'TestRunner|wm_(create|new_intent|restart|resume|pause|stop|finish|destroy|on_create|on_resume|on_paused|on_stop|on_destroy|task_removed|focused|top_resumed|activity_launch)|am_(anr|crash|kill|proc|low)|ActivityTaskManager|LockRecovery|ServiceRecovery|ActivityManager: (ANR|Displayed|Killing|Slow)|OsraBlockTrace|OsraLock|AccessibilityMonitor|AndroidRuntime|Background activity|Choreographer: Skipped' | cut -c1-300 | tail -260
    echo "LOG END $n $t"
  done < failed.txt
  grep -E 'DIALER ' log.txt | cut -c1-300
  echo "LOG BEGIN $n dialerTrace"
  grep -E 'TestRunner.*started|DIALER |OsraLockTrace|EmergencyDialer|START u0.*LockActivity|wm_on_(resume|paused)_called|wm_finish_activity' log.txt | awk '/started: /{on=index($0,"EmergencyDialerOverLockTrace")>0} on' | cut -c1-330 | tail -400
  echo "LOG END $n dialerTrace"
done
echo "ATTEMPTS $n"
