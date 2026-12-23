#!/usr/bin/env python3
"""Run and report E06 with SHADE_HOME_FALLBACK_ENABLED=false (release behavior).

Invoked inside the hosted API 34 emulator job right after the switched-on
instrumentation suite so CI visibly reports release behavior beside the
switched-on result (handfulofluck-lab/osra-security#161). Never modifies
connected AndroidTest XML outputs from the switched-on run and emits only
closed-vocabulary diagnostic frames extracted by extract-e06-diag.py.
"""

from __future__ import annotations

import importlib.util
import os
import pathlib
import secrets
import subprocess
import sys

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
EXTRACTOR_PATH = SCRIPT_DIR / "extract-e06-diag.py"
E06_TEST_TARGET = (
    "com.familyshield.agent.escape.LockEscapeInstrumentedTest"
    "#al01_e06_notificationShadeCollapsesAndStaysLocked"
)
TEST_RUNNER = "com.osratech.child.test/androidx.test.runner.AndroidJUnitRunner"


def _load_extractor():
    spec = importlib.util.spec_from_file_location("extract_e06_diag", EXTRACTOR_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load {EXTRACTOR_PATH}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _append_step_summary(status: str, frame_lines: list[str]) -> None:
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY", "").strip()
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as fh:
            fh.write("\n### E06 Switch-Off Check (Release Behavior)\n\n")
            fh.write(
                f"- **Switch state:** `SHADE_HOME_FALLBACK_ENABLED=false` (matches release builds)\n"
            )
            fh.write(f"- **Result:** **{status}**\n")
            if status != "PASS":
                fh.write(
                    "- **Status:** Known open fault on release builds until real Android 14 device "
                    "verification completes (`handfulofluck-lab/osra-security#161`). "
                    "A green switched-on CI run does **not** lift the release hold.\n"
                )
            if frame_lines:
                fh.write("\n```text\n")
                for line in frame_lines:
                    fh.write(line + "\n")
                fh.write("```\n")
    except OSError:
        pass


def main() -> int:
    extractor = _load_extractor()
    nonce = secrets.token_hex(16)
    print(
        "=== E06 switch-off check (SHADE_HOME_FALLBACK_ENABLED=false, release behavior) ===",
        flush=True,
    )
    install = subprocess.run(
        [
            "./gradlew",
            ":app:installPlayDebug",
            ":app:installPlayDebugAndroidTest",
            "-Posra.shadeHomeFallback=false",
            "--console=plain",
        ],
        check=False,
    )
    if install.returncode != 0:
        status = f"INSTALL_ERROR (exit={install.returncode})"
        print(f"E06_SWITCH_OFF_RESULT={status}", flush=True)
        _append_step_summary(status, [])
        return 0

    subprocess.run(["adb", "logcat", "-b", "main", "-c"], check=False, timeout=15)
    inst = subprocess.run(
        [
            "adb",
            "shell",
            "am",
            "instrument",
            "-w",
            "-e",
            "class",
            E06_TEST_TARGET,
            "-e",
            "e06Run",
            nonce,
            TEST_RUNNER,
        ],
        capture_output=True,
        text=True,
        check=False,
        timeout=180,
    )
    combined = (inst.stdout or "") + "\n" + (inst.stderr or "")
    passed = (inst.returncode == 0) and ("OK (1 test)" in combined) and ("FAILURES!!!" not in combined)
    status = "PASS" if passed else "FAIL (known open fault in release builds)"

    frame_lines: list[str] = []
    try:
        logcat = subprocess.run(
            ["adb", "logcat", "-b", "main", "-d", "-v", "tag", "-s", "OsraE06Trace:I"],
            capture_output=True,
            check=False,
            timeout=15,
        )
        if logcat.returncode == 0 and logcat.stdout:
            frame_lines = extractor.extract_e06_diag_bytes(
                logcat.stdout, expected_nonce=nonce
            )
    except Exception:
        frame_lines = []

    print(f"E06_SWITCH_OFF_RESULT={status}", flush=True)
    for line in frame_lines:
        print(f"SWITCH_OFF {line}", flush=True)
    _append_step_summary(status, frame_lines)
    return 0


if __name__ == "__main__":
    sys.exit(main())
