#!/usr/bin/env python3
"""Unit tests for scripts/report-e06-switch-off.py (Codex 7989804709).

Mutants stated per AGENTS.md §3:
- M1: classifying `OK (1 test)` with no diagnostic frame as PASS/NO_FAULT_SEEN ->
  `test_codex_case1_ok_without_frame_is_inconclusive` fails.
- M2: classifying instrumentation startup/crash error as FAIL/FAULT_SEEN ->
  `test_codex_case2_runner_failed_to_start_is_inconclusive` fails.
- M3: classifying `OK (0 tests)` as FAIL/FAULT_SEEN ->
  `test_codex_case3_zero_tests_is_inconclusive` fails.
- M4: classifying install failure without INCONCLUSIVE ->
  `test_codex_case4_install_failed_is_inconclusive` fails.
- M5: accepting a switch-off frame that contains `slot=HOME_FALLBACK` ->
  `test_off_frame_with_home_fallback_is_inconclusive` fails.
- M6: omitting `OSRA_SHADE_HOME_FALLBACK=false` from subprocess env ->
  `test_main_overrides_parent_env_switch_to_false` fails.
"""

from __future__ import annotations

import importlib.util
import io
import os
import pathlib
import subprocess
import unittest
from unittest import mock

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
REPORT_PATH = SCRIPT_DIR / "report-e06-switch-off.py"
EXTRACTOR_PATH = SCRIPT_DIR / "extract-e06-diag.py"


def _load_module(name: str, path: pathlib.Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


report = _load_module("report_e06_switch_off", REPORT_PATH)
extractor = _load_module("extract_e06_diag_for_report_test", EXTRACTOR_PATH)


def _valid_frame(nonce: str, outcome: str, include_home: bool = False) -> bytes:
    records = [
        "role=H1 t=120 seq=1 slot=LOCK_FOCUS_LOST locked=true ringing=false postCallFocus=UNREADABLE",
        "role=H2 t=400 seq=2 slot=FOLLOWUP locked=true ringing=false dismissReturned=false postCallHasAction15=false postCallFocus=SYSTEMUI_SYSTEM",
    ]
    if include_home:
        records.append(
            "role=H3 t=700 seq=3 slot=HOME_FALLBACK locked=true ringing=false postCallHasAction15=false homeReturned=true postCallFocus=SYSTEMUI_SYSTEM"
        )
    crc = extractor.compute_frame_crc32_hex(records)
    total_parts = 1 + len(records)
    header = (
        f"AL01_E06_DIAG v=1 run={nonce} part=0/{total_parts} outcome={outcome} "
        f"openRequested=true elapsedMs=3100 traceState=EVENTS "
        f"timeline=UNKNOWN postPkg=SYSTEMUI focus=SYSTEMUI_SHADE focusedAppIsLock=true "
        f"shadeVisibleInWm=true lockIsShowing=true lockStateActive=true serviceRunning=true "
        f"keyguardLocked=false headCount={len(records)} droppedMiddle=0 tailCount=0 "
        f"total={len(records)} crc={crc}"
    )
    lines = [f"I/OsraE06Trace: {header}"]
    for idx, rec in enumerate(records, start=1):
        lines.append(f"I/OsraE06Trace: AL01_E06_DIAG v=1 run={nonce} part={idx}/{total_parts} {rec}")
    return ("\n".join(lines) + "\n").encode("ascii")


class ReportE06SwitchOffTest(unittest.TestCase):
    def _run_main_with_mocks(
        self,
        install_rc: int,
        inst_rc: int,
        inst_stdout: str,
        logcat_bytes: bytes,
        parent_env_switch: str = "true",
    ):
        fixed_nonce = "0123456789abcdef0123456789abcdef"
        captured_install_env = {}

        def fake_run(cmd, *args, **kwargs):
            if cmd[0] == "./gradlew":
                captured_install_env.update(kwargs.get("env") or {})
                return subprocess.CompletedProcess(cmd, install_rc, "", "")
            if cmd[:3] == ["adb", "logcat", "-b"] and "-c" in cmd:
                return subprocess.CompletedProcess(cmd, 0, b"", b"")
            if cmd[:4] == ["adb", "shell", "am", "instrument"]:
                return subprocess.CompletedProcess(cmd, inst_rc, inst_stdout, "")
            if cmd[:3] == ["adb", "logcat", "-b"] and "-d" in cmd:
                return subprocess.CompletedProcess(cmd, 0, logcat_bytes, b"")
            raise AssertionError(f"Unexpected command: {cmd}")

        buf = io.StringIO()
        with mock.patch.dict(os.environ, {"OSRA_SHADE_HOME_FALLBACK": parent_env_switch, "GITHUB_STEP_SUMMARY": ""}):
            with mock.patch.object(report.secrets, "token_hex", return_value=fixed_nonce):
                with mock.patch.object(report.subprocess, "run", side_effect=fake_run):
                    with mock.patch("sys.stdout", buf):
                        rc = report.main()
        return rc, buf.getvalue(), captured_install_env

    def test_codex_case1_ok_without_frame_is_inconclusive(self):
        rc, out, _ = self._run_main_with_mocks(0, 0, "OK (1 test)\n", b"")
        self.assertEqual(rc, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=INCONCLUSIVE (missing_or_invalid_frame)", out)

    def test_codex_case2_runner_failed_to_start_is_inconclusive(self):
        rc, out, _ = self._run_main_with_mocks(
            0, 1, "INSTRUMENTATION_FAILED: com.osratech.osrakids.test/androidx.test.runner.AndroidJUnitRunner\n", b""
        )
        self.assertEqual(rc, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=INCONCLUSIVE (runner_error)", out)

    def test_codex_case3_zero_tests_is_inconclusive(self):
        rc, out, _ = self._run_main_with_mocks(0, 0, "OK (0 tests)\n", b"")
        self.assertEqual(rc, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=INCONCLUSIVE (zero_tests)", out)

    def test_codex_case4_install_failed_is_inconclusive(self):
        rc, out, _ = self._run_main_with_mocks(1, 0, "", b"")
        self.assertEqual(rc, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=INCONCLUSIVE (install_error(exit=1))", out)

    def test_valid_fault_seen_requires_single_fail_and_matching_fail_frame(self):
        nonce = "0123456789abcdef0123456789abcdef"
        rc, out, _ = self._run_main_with_mocks(
            0,
            0,
            "FAILURES!!!\nTests run: 1,  Failures: 1\n",
            _valid_frame(nonce, "FAIL", include_home=False),
        )
        self.assertEqual(rc, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=FAULT_SEEN (known_fault_observed)", out)

    def test_valid_no_fault_seen_requires_single_pass_and_matching_pass_frame(self):
        nonce = "0123456789abcdef0123456789abcdef"
        rc, out, _ = self._run_main_with_mocks(
            0,
            0,
            "OK (1 test)\n",
            _valid_frame(nonce, "PASS", include_home=False),
        )
        self.assertEqual(rc, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=NO_FAULT_SEEN (e06_passed_without_home_fallback)", out)

    def test_off_frame_with_home_fallback_is_inconclusive(self):
        nonce = "0123456789abcdef0123456789abcdef"
        rc, out, _ = self._run_main_with_mocks(
            0,
            0,
            "OK (1 test)\n",
            _valid_frame(nonce, "PASS", include_home=True),
        )
        self.assertEqual(rc, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=INCONCLUSIVE (unexpected_home_fallback_in_switch_off_frame)", out)

    def test_contradictory_runner_and_frame_outcomes_are_inconclusive(self):
        nonce = "0123456789abcdef0123456789abcdef"
        rc1, out1, _ = self._run_main_with_mocks(
            0, 0, "OK (1 test)\n", _valid_frame(nonce, "FAIL", include_home=False)
        )
        self.assertEqual(rc1, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=INCONCLUSIVE (contradictory_runner_and_frame_outcome)", out1)

        rc2, out2, _ = self._run_main_with_mocks(
            0, 0, "FAILURES!!!\nTests run: 1,  Failures: 1\n", _valid_frame(nonce, "PASS", include_home=False)
        )
        self.assertEqual(rc2, 0)
        self.assertIn("E06_SWITCH_OFF_RESULT=INCONCLUSIVE (contradictory_runner_and_frame_outcome)", out2)

    def test_main_overrides_parent_env_switch_to_false(self):
        nonce = "0123456789abcdef0123456789abcdef"
        _, _, env = self._run_main_with_mocks(
            0,
            0,
            "FAILURES!!!\nTests run: 1,  Failures: 1\n",
            _valid_frame(nonce, "FAIL", include_home=False),
            parent_env_switch="true",
        )
        self.assertEqual(env.get("OSRA_SHADE_HOME_FALLBACK"), "false")


if __name__ == "__main__":
    unittest.main()
