#!/usr/bin/env bash
# #753. Run on an idle checkout. Only the main manifest timestamp changes in the source tree.
set -euo pipefail
cd "$(dirname "$0")/../apps/child-android"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
task=:app:testPlayDebugUnitTest
run_gate() {
  ./gradlew --console=plain --no-build-cache "$task" --tests '*TransientScreenTaskTest' "$@" >"$scratch/log" 2>&1
}
expect_task() {
  run_gate "${@:2}" || { tail -40 "$scratch/log"; exit 1; }
  grep -Fx "> Task $task$1" "$scratch/log" || { tail -40 "$scratch/log"; exit 1; }
  grep -Eq '<testsuite .*tests="[1-9][0-9]*" skipped="0" failures="0" errors="0"' "$report"
}

# Mutant: omit the timestamp input. Gradle hashes the unchanged contents and skips this run.
run_gate "$@" || { tail -40 "$scratch/log"; exit 1; }
report=app/build/test-results/testPlayDebugUnitTest/TEST-com.familyshield.agent.manifest.TransientScreenTaskTest.xml
expect_task " UP-TO-DATE" "$@"
sleep 1
touch app/src/main/AndroidManifest.xml
expect_task "" "$@"
expect_task " UP-TO-DATE" "$@"

# Mutant: track the override path alone. Replacing its contents will silently reuse the pass.
merged=app/build/intermediates/merged_manifests/playDebug/processPlayDebugManifest/AndroidManifest.xml
copy="$scratch/AndroidManifest.xml"
override="-Dosra.mergedManifest.playDebug=$copy"
cp "$merged" "$copy"
expect_task "" "$override" "$@"
expect_task " UP-TO-DATE" "$override" "$@"
sed 's/android:name="com\.familyshield\.agent\.commands\.RingActivity"/& android:taskAffinity=""/' "$merged" > "$copy"
if run_gate "$override" "$@"; then
  echo "The invalid RingActivity override passed or was skipped" >&2
  exit 1
fi
grep -Fx "> Task $task FAILED" "$scratch/log"
grep -Fq "RingActivity must NOT declare a task affinity" "$report"
echo "RingActivity regression detected"
cp "$merged" "$copy"
expect_task "" "$override" "$@"
expect_task "" "$@"
