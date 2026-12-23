set -e
git rm -rq apps/child-android; git checkout "$1" -- apps/child-android; echo "SOURCE $1"
python3 - <<'PY'
p="apps/child-android/app/src/androidTest/java/com/familyshield/agent/escape/SosEscapeInstrumentedTest.kt"
s=open(p).read(); i=s.index('        assertNotNull("SOS button must be visible on SosActivity"')
s=s[:i]+"""        run {
            fun sh(c: String) = EscapeTestSupport.runShell(instrumentation, c)
            android.util.Log.i("PROBE", "button=${sosBtn != null} showing=${SosActivity.isShowing} " +
                sh("dumpsys window").lines().filter { "mCurrentFocus" in it })
        }
"""+s[i:]
open(p,"w").write(s)
PY
