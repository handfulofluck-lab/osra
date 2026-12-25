#!/usr/bin/env python3
"""Orchestrate #2004 hosted API 34 emulator runs (full suite + switch-off report, or targeted evidence rows)."""

from __future__ import annotations

import os
import re
import subprocess
import sys

VALID_MODES = ("", "forced20_on", "forced20_off", "launcher_tap20", "swipes100", "vetoes5")


DEVICE_LOG = "device-log.txt"
NOT_ANSWERING = re.compile(r"is not responding|ANR in|Input dispatching timed out|keyDispatchingTimedOut|OsraMainThread")
OUR_APP = "com.osratech.child"


def print_not_answering(path: str = DEVICE_LOG) -> None:
    """What the device logged when an app did not answer in time (#741).

    Android writes no report of its own for an app under instrumentation, so the whole log is recorded from the start.
    """
    with open(path, encoding="utf-8", errors="replace") as log:
        lines = log.read().splitlines()
    hits = [i for i, line in enumerate(lines) if NOT_ANSWERING.search(line)]
    print(f"=== Did not answer in time: {len(hits)} of {len(lines)} lines ===", flush=True)
    print("\n".join(lines[i][:300] for i in hits[-400:]) or "none", flush=True)
    ours = [i for i in hits if OUR_APP in lines[i] and "OsraMainThread" not in lines[i]]
    if ours:
        print("=== Device log around the last one in our app ===", flush=True)
        print("\n".join(line[:300] for line in lines[max(0, ours[-1] - 1500) : ours[-1] + 100]), flush=True)


def main() -> int:
    mode = os.environ.get("E06_MODE", "").strip()
    if mode not in VALID_MODES:
        print(f"::error::Unsupported e06_mode={mode!r}; expected one of {VALID_MODES}", flush=True)
        return 1

    subprocess.run(["adb", "logcat", "-G", "8M"], check=False)
    subprocess.run(["adb", "logcat", "-c"], check=False)

    if mode == "":
        with open(DEVICE_LOG, "wb") as log:
            recorder = subprocess.Popen(
                ["adb", "logcat", "-b", "main,system,events,crash", "-v", "threadtime"], stdout=log, stderr=subprocess.DEVNULL
            )
        rc = subprocess.run(
            [
                "python3",
                "../../scripts/extract-e06-diag.py",
                "--inject-run-arg",
                "--",
                "./gradlew",
                ":app:connectedPlayDebugAndroidTest",
                "--console=plain",
            ],
            check=False,
        ).returncode
        recorder.terminate()
        recorder.wait()
        if rc != 0:
            print_not_answering()
            return rc
        return subprocess.run(
            ["python3", "../../scripts/report-e06-switch-off.py"],
            check=False,
        ).returncode

    env = dict(os.environ)
    if mode == "forced20_on":
        env["OSRA_SHADE_HOME_FALLBACK"] = "true"
        cmd = [
            "./gradlew",
            ":app:connectedPlayDebugAndroidTest",
            "-Posra.shadeHomeFallback=true",
            "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_forcedRefusedShadeRecoversWithinLimit",
            "-Pandroid.testInstrumentationRunnerArguments.e06ForcedRounds=20",
            "--console=plain",
        ]
    elif mode == "forced20_off":
        env["OSRA_SHADE_HOME_FALLBACK"] = "false"
        cmd = [
            "./gradlew",
            ":app:connectedPlayDebugAndroidTest",
            "-Posra.shadeHomeFallback=false",
            "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_forcedRefusedShadeRecoversWithinLimit",
            "-Pandroid.testInstrumentationRunnerArguments.e06ForcedRounds=5",
            "--console=plain",
        ]
    elif mode == "launcher_tap20":
        env["OSRA_SHADE_HOME_FALLBACK"] = "true"
        cmd = [
            "./gradlew",
            ":app:connectedPlayDebugAndroidTest",
            "-Posra.shadeHomeFallback=true",
            "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_launcherTapDuringFallbackDoesNotOpenApp",
            "-Pandroid.testInstrumentationRunnerArguments.e06LauncherTapRounds=20",
            "--console=plain",
        ]
    elif mode == "swipes100":
        env["OSRA_SHADE_HOME_FALLBACK"] = "true"
        cmd = [
            "./gradlew",
            ":app:connectedPlayDebugAndroidTest",
            "-Posra.shadeHomeFallback=true",
            "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_fiveQuickSwipesHundredRounds",
            "-Pandroid.testInstrumentationRunnerArguments.e06QuickSwipeTarget=100",
            "--console=plain",
        ]
    else:  # vetoes5
        env["OSRA_SHADE_HOME_FALLBACK"] = "true"
        cmd = [
            "./gradlew",
            ":app:connectedPlayDebugAndroidTest",
            "-Posra.shadeHomeFallback=true",
            "-Pandroid.testInstrumentationRunnerArguments.class="
            "com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_vetoSos_noHomeNoClose,"
            "com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_vetoRing_noHomeNoClose,"
            "com.familyshield.agent.escape.LockEscapeInstrumentedTest#al01_e06_vetoCall_noHomeNoClose",
            "-Pandroid.testInstrumentationRunnerArguments.e06VetoRounds=5",
            "--console=plain",
        ]

    print(f"Running ({mode}): {' '.join(cmd)}", flush=True)
    rc = subprocess.run(cmd, env=env, check=False).returncode
    print("=== OSRA_E06_ROWS logcat ===", flush=True)
    subprocess.run(["adb", "logcat", "-d", "-s", "OSRA_E06_ROWS:I", "OsraE06Trace:I"], check=False)
    if mode == "forced20_off":
        if rc == 0:
            print("::error::Negative control forced20_off unexpectedly passed with switch OFF", flush=True)
            return 1
        print(f"Negative control forced20_off failed as expected with switch OFF (gradle rc={rc})", flush=True)
        return 0
    return rc


if __name__ == "__main__":
    sys.exit(main())
