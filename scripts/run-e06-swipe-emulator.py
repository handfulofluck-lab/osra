#!/usr/bin/env python3
"""Run child-android instrumentation tests (full suite or AL01/E06 finger-swipe rounds) and print OSRA_E06_SWIPE logcat."""
import os
import subprocess
import sys


def main() -> int:
    rounds_raw = os.environ.get("E06_SWIPE_ROUNDS", "").strip()
    burst_raw = os.environ.get("E06_SWIPE_BURST_ROUNDS", "").strip()
    subprocess.run(["adb", "logcat", "-c"], check=False)

    if rounds_raw and burst_raw:
        print(
            "::error::Specify at most one of e06_swipe_rounds or e06_swipe_burst_rounds",
            flush=True,
        )
        return 1

    if rounds_raw:
        if not rounds_raw.isdigit() or not (1 <= int(rounds_raw) <= 50):
            print(
                f"::error::e06_swipe_rounds must be an integer between 1 and 50 (got {rounds_raw!r})",
                flush=True,
            )
            return 1
        rounds = int(rounds_raw)
        cmd = [
            "./gradlew",
            ":app:connectedPlayDebugAndroidTest",
            "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_swipeNotificationShadeCollapsesAndStaysLocked",
            f"-Pandroid.testInstrumentationRunnerArguments.e06SwipeRounds={rounds}",
            "--console=plain",
        ]
    elif burst_raw:
        if not burst_raw.isdigit() or not (1 <= int(burst_raw) <= 20):
            print(
                f"::error::e06_swipe_burst_rounds must be an integer between 1 and 20 (got {burst_raw!r})",
                flush=True,
            )
            return 1
        burst_rounds = int(burst_raw)
        cmd = [
            "./gradlew",
            ":app:connectedPlayDebugAndroidTest",
            "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_quickSwipeBurstsCollapseAndKeepLock",
            f"-Pandroid.testInstrumentationRunnerArguments.e06BurstRounds={burst_rounds}",
            "--console=plain",
        ]
    else:
        cmd = ["./gradlew", ":app:connectedPlayDebugAndroidTest", "--console=plain"]

    print(f"Running: {' '.join(cmd)}", flush=True)
    rc = subprocess.run(cmd, check=False).returncode
    print("=== OSRA_E06_SWIPE logcat ===", flush=True)
    subprocess.run(["adb", "logcat", "-d", "-s", "OSRA_E06_SWIPE:I"], check=False)
    return rc


if __name__ == "__main__":
    sys.exit(main())
