#!/usr/bin/env bash
# Trace branch only, never merged: the suite exactly as the pull request job runs it, again and again, with the phone's log around
# the emergency dialer rows of every attempt, passing ones too, and around every failure.
set -u
adb logcat -G 64M
end=$((SECONDS + 3300)); n=0
while [ $SECONDS -lt $end ]; do
  n=$((n + 1)); echo "ATTEMPT $n"
  adb logcat -c
  ./gradlew :app:connectedPlayDebugAndroidTest --console=plain > out.txt 2>&1
  adb logcat -d -b main,system,events,crash -v time > log.txt
  grep -E 'Tests [0-9]+/[0-9]+ completed' out.txt | tail -1
  grep -oE 'TestRunner\([ 0-9]+\): failed: [a-zA-Z0-9_]+' log.txt | sed 's/.*failed: //' | sort -u > failed.txt
  sed 's/^/FAILED /' failed.txt
  for t in $( { echo recoveryKeepsTheEmergencyDialerInFront; echo recoveryKeepsTheEmergencyDialerInFrontWithoutTheService; cat failed.txt; } | sort -u); do
    echo "LOG BEGIN $n $t"
    awk -v r=" started: $t(" -v e=" finished: $t(" '{l[NR]=$0} index($0,r){b=NR} index($0,e){z=NR} END{if(!b)exit; if(!z)z=NR; s=b-400; if(s<1)s=1; for(i=s;i<=z;i++)print l[i]}' log.txt \
      | grep -E 'TestRunner|wm_|am_(anr|crash|kill|proc|low)|ActivityTaskManager|LockRecovery|ServiceRecovery|LockActivity|AccessibilityMonitor|AndroidRuntime|InputDispatcher|input_|sysui_|Background|UiObject2|UiDevice|Choreographer: Skipped|EmergencyDialer' \
      | grep -vE 'Long monitor|dvm_lock' | cut -c1-300 | tail -300
    echo "LOG END $n $t"
  done
done
echo "ATTEMPTS $n"
