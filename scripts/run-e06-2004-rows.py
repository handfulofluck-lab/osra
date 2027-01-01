#!/usr/bin/env python3
"""Orchestrate #2004 hosted API 34 emulator runs (full suite + switch-off report, or targeted evidence rows)."""

from __future__ import annotations

import os
import subprocess
import sys

VALID_MODES = ("", "forced20_on", "forced20_off", "launcher_tap20", "swipes100", "vetoes5")


def main() -> int:
    mode = os.environ.get("E06_MODE", "").strip()
    if mode not in VALID_MODES:
        print(f"::error::Unsupported e06_mode={mode!r}; expected one of {VALID_MODES}", flush=True)
        return 1

    subprocess.run(["adb", "logcat", "-G", "8M"], check=False)
    subprocess.run(["adb", "logcat", "-c"], check=False)

    if mode == "":
        build_full = subprocess.run(
            ["./gradlew", ":app:assembleFullDebug", "--console=plain"],
            check=False,
        ).returncode
        if build_full != 0:
            return build_full
        push_full = subprocess.run(
            [
                "adb",
                "push",
                "app/build/outputs/apk/full/debug/app-full-debug.apk",
                "/data/local/tmp/osra-full-debug.apk",
            ],
            check=False,
        ).returncode
        if push_full != 0:
            return push_full
        try:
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
        finally:
            subprocess.run(["adb", "shell", "rm", "-f", "/data/local/tmp/osra-full-debug.apk"], check=False)
            subprocess.run(["adb", "uninstall", "com.osratech.child.full"], check=False)
        print("=== OSRA_AO02_ROWS logcat ===", flush=True)
        subprocess.run(["adb", "logcat", "-d", "-s", "OSRA_AO02_ROWS:I"], check=False)
        if rc != 0:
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
