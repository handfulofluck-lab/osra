import subprocess,sys
sys.exit(subprocess.call(["./gradlew","connectedPlayDebugAndroidTest","-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LocationPageOpensInstrumentedTest"]))
