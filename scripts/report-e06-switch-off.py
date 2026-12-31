#!/usr/bin/env python3
"""Run and report E06 with Play debug + SHADE_HOME_FALLBACK_ENABLED=false (matching release default).

Invoked inside the hosted API 34 emulator job right after the switched-on
instrumentation suite so CI visibly reports switch-off behavior beside the
switched-on result (handfulofluck-lab/osra-security#161). Never modifies
connected AndroidTest XML outputs from the switched-on run, explicitly forces
`OSRA_SHADE_HOME_FALLBACK=false` in the subprocess environment alongside
`-Posra.shadeHomeFallback=false`, and classifies every non-evidential outcome
(install error, runner failure, zero tests, absent/malformed/contradictory
frame, or unexpected Home attempt) strictly as `INCONCLUSIVE`.
"""

from __future__ import annotations

import importlib.util
import os
import pathlib
import re
import secrets
import subprocess
import sys
from typing import Mapping, Optional, Sequence, Tuple

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
EXTRACTOR_PATH = SCRIPT_DIR / "extract-e06-diag.py"
E06_TEST_TARGET = (
    "com.familyshield.agent.escape.LockEscapeInstrumentedTest"
    "#al01_e06_notificationShadeCollapsesAndStaysLocked"
)
TEST_RUNNER = "com.osratech.osrakids.test/androidx.test.runner.AndroidJUnitRunner"

STATUS_FAULT_SEEN = "FAULT_SEEN"
STATUS_NO_FAULT_SEEN = "NO_FAULT_SEEN"
STATUS_INCONCLUSIVE = "INCONCLUSIVE"

_HEADER_OUTCOME_RE = re.compile(r"\boutcome=(PASS|FAIL)\b")
_SINGLE_TEST_PASS_RE = re.compile(r"OK \(1 test\)")
_ZERO_TESTS_RE = re.compile(r"OK \(0 tests\)")
_SINGLE_TEST_FAIL_RE = re.compile(r"Tests run:\s*1,\s*Failures:\s*1\b")
_RUNNER_INFRA_ERROR_RE = re.compile(
    r"(INSTRUMENTATION_FAILED|INSTRUMENTATION_RESULT:\s*shortMsg=Process crashed|"
    r"Unable to find instrumentation info|Process crashed)",
    re.IGNORECASE,
)


def _load_extractor():
    spec = importlib.util.spec_from_file_location("extract_e06_diag", EXTRACTOR_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load {EXTRACTOR_PATH}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def build_switch_off_env(base_env: Optional[Mapping[str, str]] = None) -> dict[str, str]:
    """Return subprocess environment with OSRA_SHADE_HOME_FALLBACK explicitly pinned to false."""
    env = dict(os.environ if base_env is None else base_env)
    env["OSRA_SHADE_HOME_FALLBACK"] = "false"
    return env


def classify_switch_off_result(
    install_rc: int,
    inst_rc: Optional[int],
    inst_output: str,
    frame_lines: Sequence[str],
) -> Tuple[str, str]:
    """Classify the switch-off comparison into (status, reason).

    Returns one of:
    - `(STATUS_FAULT_SEEN, "known_fault_observed")`: single test ran and failed,
      matched fresh CRC-validated `outcome=FAIL` frame, zero Home attempts.
    - `(STATUS_NO_FAULT_SEEN, "e06_passed_without_home_fallback")`: single test
      ran and passed, matched fresh CRC-validated `outcome=PASS` frame, zero Home attempts.
    - `(STATUS_INCONCLUSIVE, <reason>)`: install error, runner startup/crash error,
      zero tests, missing/invalid frame, contradictory runner/frame outcomes, or any
      `slot=HOME_FALLBACK` entry in a switch-off frame.
    """
    if install_rc != 0:
        return STATUS_INCONCLUSIVE, f"install_error(exit={install_rc})"

    if inst_rc is None:
        return STATUS_INCONCLUSIVE, "runner_not_executed"

    if _RUNNER_INFRA_ERROR_RE.search(inst_output):
        return STATUS_INCONCLUSIVE, "runner_error"

    if _ZERO_TESTS_RE.search(inst_output):
        return STATUS_INCONCLUSIVE, "zero_tests"

    runner_passed = (
        inst_rc == 0
        and _SINGLE_TEST_PASS_RE.search(inst_output) is not None
        and "FAILURES!!!" not in inst_output
    )
    runner_failed_single = (
        "FAILURES!!!" in inst_output
        and _SINGLE_TEST_FAIL_RE.search(inst_output) is not None
    )

    if not runner_passed and not runner_failed_single:
        return STATUS_INCONCLUSIVE, f"runner_error(exit={inst_rc})"

    if not frame_lines:
        return STATUS_INCONCLUSIVE, "missing_or_invalid_frame"

    header_match = _HEADER_OUTCOME_RE.search(frame_lines[0])
    if header_match is None:
        return STATUS_INCONCLUSIVE, "missing_or_invalid_frame"
    frame_outcome = header_match.group(1)

    if any("slot=HOME_FALLBACK" in line for line in frame_lines[1:]):
        return STATUS_INCONCLUSIVE, "unexpected_home_fallback_in_switch_off_frame"

    if runner_passed and frame_outcome == "PASS":
        return STATUS_NO_FAULT_SEEN, "e06_passed_without_home_fallback"
    if runner_failed_single and frame_outcome == "FAIL":
        return STATUS_FAULT_SEEN, "known_fault_observed"

    return STATUS_INCONCLUSIVE, "contradictory_runner_and_frame_outcome"


def _append_step_summary(status: str, reason: str, frame_lines: Sequence[str]) -> None:
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY", "").strip()
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as fh:
            fh.write("\n### E06 Switch-Off Check (Play Debug, Release Default)\n\n")
            fh.write(
                "- **Build & switch state:** Play debug with `SHADE_HOME_FALLBACK_ENABLED=false` "
                "(matches release default; not a release binary)\n"
            )
            fh.write(f"- **Result:** **{status}** (`{reason}`)\n")
            if status == STATUS_FAULT_SEEN:
                fh.write(
                    "- **Status:** Known open fault observed with the Home fallback off "
                    "(`handfulofluck-lab/osra-security#161`). A green switched-on CI run does "
                    "**not** lift the release hold.\n"
                )
            elif status == STATUS_INCONCLUSIVE:
                fh.write(
                    "- **Status:** Comparison inconclusive — does not establish either a pass or "
                    "the known fault.\n"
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
        "=== E06 switch-off check (Play debug, SHADE_HOME_FALLBACK_ENABLED=false) ===",
        flush=True,
    )
    off_env = build_switch_off_env()
    install = subprocess.run(
        [
            "./gradlew",
            ":app:installPlayDebug",
            ":app:installPlayDebugAndroidTest",
            "-Posra.shadeHomeFallback=false",
            "--console=plain",
        ],
        env=off_env,
        check=False,
    )
    if install.returncode != 0:
        status, reason = classify_switch_off_result(install.returncode, None, "", [])
        print(f"E06_SWITCH_OFF_RESULT={status} ({reason})", flush=True)
        _append_step_summary(status, reason, [])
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

    status, reason = classify_switch_off_result(
        install_rc=install.returncode,
        inst_rc=inst.returncode,
        inst_output=combined,
        frame_lines=frame_lines,
    )
    print(f"E06_SWITCH_OFF_RESULT={status} ({reason})", flush=True)
    for line in frame_lines:
        print(f"SWITCH_OFF {line}", flush=True)
    _append_step_summary(status, reason, frame_lines)
    return 0


if __name__ == "__main__":
    sys.exit(main())
