import subprocess, sys
rc = subprocess.call(["./gradlew", "connectedPlayDebugAndroidTest", "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LocationPageOpensInstrumentedTest"])
subprocess.call("adb logcat -d -v time -s AccessibilityMonitor:I LocationOffController:I | grep '#1438'", shell=True)
sys.exit(rc)
