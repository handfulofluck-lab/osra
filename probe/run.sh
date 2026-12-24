T=apps/child-android/app/src/androidTest/java/com/familyshield/agent/escape/SosNotSentInstrumentedTest.kt
M=apps/child-android/app/src/main/java/com/familyshield/agent/sos/SosNotSentActivity.kt
force() { python3 - "$T" <<'P'
import sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read()
o="app.startActivity(SosNotSentActivity.intent(app, Status.EXPIRED))"; assert s.count(o)==1
s=s.replace(o,o+"\n app.startActivity(Intent(app, LockActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED))")
open(p,'w',encoding='utf-8').write(s)
P
}
case $1 in
  old-forced) cp probe/old.kt $T; force;;
  new-forced) force;;
  mutant*) sed -i 's/if (SosNotSentNotice.isLocked(this)) finish()/if (false) finish()/' $M; grep -n "if (false)" $M;;
esac
cd apps/child-android; mkdir -p shots; adb logcat -G 16M
for i in $(seq 1 12); do
  adb logcat -b all -c
  timeout 300 ./gradlew :app:connectedPlayDebugAndroidTest --console=plain -Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.SosNotSentInstrumentedTest#wordsWaitForLockAndStayUntilTheChildClosesThem > shots/run$i.out 2>&1; echo "RUN $1 $i exit $?"
  adb logcat -b all -d -v threadtime | gzip > shots/run$i.log.gz
  grep -E "^e:|AssertionError|escape\..*FAILED" shots/run$i.out | sort -u | cut -c1-240
done
exit 0
