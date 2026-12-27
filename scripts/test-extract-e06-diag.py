#!/usr/bin/env python3
"""Offline synthetic controls for scripts/extract-e06-diag.py (osra-security#161).

Mutants stated beside controls per AGENTS.md §3:
- M-CI-EXIT: ignore Gradle exit code or overwrite it when adb/extractor/stdout fails ->
  exit-code preservation tests (0, 1, 137, POSIX -9) fail RED.
- M-CI-NONCE: omit run-nonce check or accept `run=none` / foreign nonce ->
  wrong-nonce, run=none, and failed-clear prior-PASS controls fail RED.
- M-CI-NONCE-LEAK: leave `run=<nonce>` in extracted stdout ->
  nonce-omission assertions fail RED.
- M-CI-FRAME: accept missing, duplicate, out-of-order, second-frame, or interleaved
  foreign-run parts -> framing negative controls fail RED.
- M-CI-CRC: skip CRC32 verification or change CRC framing ->
  CRC off-by-one and cross-language golden CRC32 controls fail RED.
- M-CI-LEN: drop or relax `max_line_bytes` check ->
  parameterized actual_max - 1 and 513-byte line controls fail RED.
- M-CI-SPLIT: switch raw LF byte splitting back to `str.splitlines()` ->
  vertical-tab / U+0085 / U+2028 / bare-CR smuggling controls fail RED.
- M-CI-OPEN: loosen regex or domain checks (action IDs, Int32/Int64 ceilings,
  counts, timeline consistency) -> schema & canary-taint negative controls fail RED.
"""

from __future__ import annotations

import importlib.util
import io
import os
import subprocess
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import List, Optional, Sequence
from unittest import mock

SCRIPT_PATH = Path(__file__).resolve().parent / "extract-e06-diag.py"
_SPEC = importlib.util.spec_from_file_location("extract_e06_diag", SCRIPT_PATH)
assert _SPEC is not None and _SPEC.loader is not None
mod = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(mod)

NONCE_A = "0123456789abcdef0123456789abcdef"
NONCE_B = "fedcba9876543210fedcba9876543210"
NONCE_GOLD = "00112233445566778899aabbccddeeff"


def make_record(
    t: int,
    seq: int,
    slot: str = "TRIGGER_WINDOW_STATE",
    locked: bool = True,
    ringing: bool = False,
    dismiss_returned: Optional[bool] = False,
    post_has_action15: Optional[bool] = True,
    expand_returned: Optional[bool] = None,
    post_focus: Optional[str] = "SYSTEMUI_SYSTEM",
    panel: Optional[str] = "REFUSED",
    offers: Optional[bool] = True,
    area_pct: Optional[int] = 92,
    scanned: Optional[int] = 14,
    ids: Optional[str] = "16+524288",
) -> str:
    parts = [
        f"t={t}",
        f"seq={seq}",
        f"slot={slot}",
        f"locked={'true' if locked else 'false'}",
        f"ringing={'true' if ringing else 'false'}",
    ]
    if dismiss_returned is not None:
        parts.append(f"dismissReturned={'true' if dismiss_returned else 'false'}")
    if post_has_action15 is not None:
        parts.append(f"postCallHasAction15={'true' if post_has_action15 else 'false'}")
    if expand_returned is not None:
        parts.append(f"expandReturned={'true' if expand_returned else 'false'}")
    if post_focus is not None:
        parts.append(f"postCallFocus={post_focus}")
    if panel is not None:
        parts.append(f"panel={panel}")
        if offers is not None:
            parts.append(f"offers={'true' if offers else 'false'}")
        if area_pct is not None:
            parts.append(f"areaPct={area_pct}")
        if scanned is not None:
            parts.append(f"scanned={scanned}")
        parts.append(f"ids={ids if ids is not None else '0'}")
    return " ".join(parts)


def make_frame_payloads(
    nonce: str = NONCE_A,
    outcome: str = "FAIL",
    open_requested: bool = True,
    elapsed_ms: int = 8005,
    trace_state: str = "EVENTS",
    timeline: str = "DISMISS_REFUSED_POST_PRESENT",
    post_pkg: str = "SYSTEMUI",
    focus: str = "SYSTEMUI_SHADE",
    focused_app_is_lock: str = "false",
    shade_visible: str = "true",
    lock_is_showing: bool = False,
    lock_state_active: bool = True,
    service_running: bool = True,
    keyguard_locked: str = "false",
    head_records: Optional[Sequence[str]] = None,
    dropped_middle: int = 0,
    tail_records: Optional[Sequence[str]] = None,
    crc_override: Optional[str] = None,
) -> List[str]:
    head = list(head_records or [])
    tail = list(tail_records or [])
    total = len(head) + dropped_middle + len(tail)
    total_parts = 1 + len(head) + len(tail)

    role_records: List[str] = []
    for idx, rec in enumerate(head, start=1):
        role_records.append(f"role=H{idx} {rec}")
    for idx, rec in enumerate(tail, start=1):
        role_records.append(f"role=T{idx} {rec}")

    crc = crc_override if crc_override is not None else mod.compute_frame_crc32_hex(role_records)
    header = (
        f"AL01_E06_DIAG v=1 run={nonce} part=0/{total_parts} "
        f"outcome={outcome} openRequested={'true' if open_requested else 'false'} "
        f"elapsedMs={elapsed_ms} traceState={trace_state} timeline={timeline} "
        f"postPkg={post_pkg} focus={focus} focusedAppIsLock={focused_app_is_lock} "
        f"shadeVisibleInWm={shade_visible} lockIsShowing={'true' if lock_is_showing else 'false'} "
        f"lockStateActive={'true' if lock_state_active else 'false'} "
        f"serviceRunning={'true' if service_running else 'false'} "
        f"keyguardLocked={keyguard_locked} "
        f"headCount={len(head)} droppedMiddle={dropped_middle} tailCount={len(tail)} "
        f"total={total} crc={crc}"
    )
    lines = [header]
    for idx, rp in enumerate(role_records, start=1):
        lines.append(f"AL01_E06_DIAG v=1 run={nonce} part={idx}/{total_parts} {rp}")
    return lines


def make_dense_8_plus_16_frame(
    nonce: str = NONCE_A,
    outcome: str = "FAIL",
    dropped_middle: int = 12,
    worst_case: bool = False,
) -> List[str]:
    if worst_case:
        max_ids = "+".join(str(mod.INT32_MAX - (11 - i)) for i in range(12))
        dropped = mod.INT32_MAX - 8 - 16
        head = [
            make_record(
                t=mod.INT64_MAX,
                seq=i,
                slot="TRIGGER_WINDOW_STATE",
                locked=False,
                ringing=False,
                dismiss_returned=False,
                post_has_action15=False,
                expand_returned=False,
                post_focus="SYSTEMUI_SYSTEM",
                panel="NOT_TARGET",
                offers=False,
                area_pct=100,
                scanned=40,
                ids=max_ids,
            )
            for i in range(1, 9)
        ]
        tail = [
            make_record(
                t=mod.INT64_MAX,
                seq=8 + dropped + j,
                slot="TRIGGER_WINDOW_STATE",
                locked=False,
                ringing=False,
                dismiss_returned=False,
                post_has_action15=False,
                expand_returned=False,
                post_focus="SYSTEMUI_SYSTEM",
                panel="NOT_TARGET",
                offers=False,
                area_pct=100,
                scanned=40,
                ids=max_ids,
            )
            for j in range(1, 17)
        ]
        return make_frame_payloads(
            nonce=nonce,
            outcome=outcome,
            open_requested=False,
            elapsed_ms=mod.INT64_MAX,
            trace_state="EVENTS",
            timeline="DISMISS_ACCEPTED_UNCONFIRMED_FOCUS",
            post_pkg="SYSTEMUI",
            focus="SYSTEMUI_SHADE",
            focused_app_is_lock="false",
            shade_visible="false",
            lock_is_showing=False,
            lock_state_active=False,
            service_running=False,
            keyguard_locked="false",
            head_records=head,
            dropped_middle=dropped,
            tail_records=tail,
        )

    head = [make_record(t=10 * i, seq=i) for i in range(1, 9)]
    tail = [make_record(t=500 + 10 * j, seq=8 + dropped_middle + j) for j in range(1, 17)]
    return make_frame_payloads(
        nonce=nonce,
        outcome=outcome,
        elapsed_ms=8005 if outcome == "FAIL" else 210,
        post_pkg="SYSTEMUI" if outcome == "FAIL" else "UNKNOWN",
        focus="SYSTEMUI_SHADE" if outcome == "FAIL" else "UNKNOWN",
        focused_app_is_lock="false" if outcome == "FAIL" else "null",
        shade_visible="true" if outcome == "FAIL" else "null",
        lock_is_showing=(outcome == "PASS"),
        keyguard_locked="false" if outcome == "FAIL" else "null",
        head_records=head,
        dropped_middle=dropped_middle,
        tail_records=tail,
    )


def wrap_logcat(payloads: Sequence[str], prefix: str = "I/OsraE06Trace: ") -> bytes:
    return ("\n".join(f"{prefix}{p}" for p in payloads) + "\n").encode("ascii")


class ExtractE06MultiLineTests(unittest.TestCase):
    def test_complete_pass_and_fail_at_8_plus_16_with_unrelated_noise(self) -> None:
        for outcome in ("PASS", "FAIL"):
            frame = make_dense_8_plus_16_frame(nonce=NONCE_A, outcome=outcome, dropped_middle=12)
            self.assertEqual(len(frame), 25)
            mixed: List[bytes] = [
                b"--------- beginning of main",
                b"I/ActivityManager: Start proc com.example.unrelated (non-ascii: \xc3\xa9)",
            ]
            for idx, payload in enumerate(frame):
                mixed.append(f"I/OsraE06Trace: {payload}".encode("ascii"))
                if idx in (0, 5, 17):
                    mixed.append(b"D/SystemUI: unrelated window redraw noise")
            mixed.append(b"W/WindowManager: trailing unrelated line")
            raw = b"\n".join(mixed) + b"\n"

            out = mod.extract_e06_diag_bytes(raw, expected_nonce=NONCE_A)
            self.assertEqual(len(out), 25)
            self.assertTrue(out[0].startswith(f"AL01_E06_DIAG v=1 part=0/25 outcome={outcome} "))
            self.assertTrue(out[1].startswith("AL01_E06_DIAG v=1 part=1/25 role=H1 "))
            self.assertTrue(out[8].startswith("AL01_E06_DIAG v=1 part=8/25 role=H8 "))
            self.assertTrue(out[9].startswith("AL01_E06_DIAG v=1 part=9/25 role=T1 "))
            self.assertTrue(out[24].startswith("AL01_E06_DIAG v=1 part=24/25 role=T16 "))
            # Mutant M-CI-NONCE-LEAK: nonce must NEVER appear in extracted report.
            for line in out:
                self.assertNotIn(NONCE_A, line)
                self.assertNotIn("run=", line)

    def test_empty_record_frame_crc_00000000(self) -> None:
        for state in ("SERVICE_UNBOUND", "NO_SERVICE_EVENT"):
            frame = make_frame_payloads(
                nonce=NONCE_A,
                outcome="FAIL",
                trace_state=state,
                timeline="UNKNOWN",
                head_records=[],
                dropped_middle=0,
                tail_records=[],
            )
            self.assertEqual(len(frame), 1)
            self.assertTrue(frame[0].endswith(" total=0 crc=00000000"))
            out = mod.extract_e06_diag_bytes(wrap_logcat(frame), expected_nonce=NONCE_A)
            self.assertEqual(len(out), 1)
            self.assertTrue(out[0].endswith(" total=0 crc=00000000"))
            self.assertNotIn(NONCE_A, out[0])

    def test_cross_language_crc32_golden_vector_matches_kotlin(self) -> None:
        # Must match E06ShadeDiagnosticsTest golden vector ("1738dc5b").
        r1 = make_record(
            t=15,
            seq=1,
            slot="TRIGGER_WINDOW_STATE",
            locked=True,
            ringing=False,
            dismiss_returned=False,
            post_has_action15=True,
            expand_returned=None,
            post_focus="SYSTEMUI_SYSTEM",
            panel=None,
        )
        r2 = make_record(
            t=40,
            seq=2,
            slot="PANEL_COLLAPSE",
            locked=True,
            ringing=False,
            dismiss_returned=None,
            post_has_action15=None,
            expand_returned=None,
            post_focus=None,
            panel="REFUSED",
            offers=True,
            area_pct=92,
            scanned=14,
            ids="16+524288",
        )
        frame = make_frame_payloads(
            nonce=NONCE_GOLD,
            outcome="FAIL",
            head_records=[r1, r2],
            dropped_middle=0,
            tail_records=[],
        )
        self.assertTrue(frame[0].endswith(" total=2 crc=1738dc5b"), frame[0])
        out = mod.extract_e06_diag_bytes(wrap_logcat(frame), expected_nonce=NONCE_GOLD)
        self.assertEqual(len(out), 3)
        self.assertTrue(out[0].endswith(" total=2 crc=1738dc5b"))

    def test_worst_case_capped_frame_and_separate_limit_minus_one_check(self) -> None:
        frame = make_dense_8_plus_16_frame(nonce=NONCE_A, outcome="FAIL", worst_case=True)
        self.assertEqual(len(frame), 25)
        actual_max = max(len(line.encode("ascii")) for line in frame)
        self.assertLessEqual(actual_max, mod.MAX_FRAME_LINE_BYTES)
        raw = wrap_logcat(frame)

        # Passes at default 512 bytes and at exact actual_max.
        self.assertEqual(len(mod.extract_e06_diag_bytes(raw, expected_nonce=NONCE_A)), 25)
        self.assertEqual(
            len(mod.extract_e06_diag_bytes(raw, expected_nonce=NONCE_A, max_line_bytes=actual_max)),
            25,
        )
        # Mutant M-CI-LEN: reducing the limit by 1 rejects the previously valid frame.
        self.assertEqual(
            mod.extract_e06_diag_bytes(raw, expected_nonce=NONCE_A, max_line_bytes=actual_max - 1),
            [],
        )
        # Also verify extract_e06_diag_lines enforces the same limit-minus-1 boundary.
        text_lines = [f"I/OsraE06Trace: {p}\n" for p in frame]
        self.assertEqual(
            len(mod.extract_e06_diag_lines(text_lines, expected_nonce=NONCE_A, max_line_bytes=actual_max)),
            25,
        )
        self.assertEqual(
            mod.extract_e06_diag_lines(text_lines, expected_nonce=NONCE_A, max_line_bytes=actual_max - 1),
            [],
        )

    def test_line_one_byte_over_512_cap_rejected(self) -> None:
        # Synthetic line explicitly 513 bytes (1 byte over 512) must give zero output.
        oversized = "AL01_E06_DIAG v=1 run=" + NONCE_A + " " + ("x" * (513 - len("AL01_E06_DIAG v=1 run=") - 32 - 1))
        self.assertEqual(len(oversized), 513)
        raw = f"I/OsraE06Trace: {oversized}\n".encode("ascii")
        self.assertEqual(mod.extract_e06_diag_bytes(raw, expected_nonce=NONCE_A), [])

    def test_missing_part_rejected(self) -> None:
        frame = make_dense_8_plus_16_frame(nonce=NONCE_A)
        for drop_idx in (0, 1, 12, 24):
            partial = [line for idx, line in enumerate(frame) if idx != drop_idx]
            self.assertEqual(
                mod.extract_e06_diag_bytes(wrap_logcat(partial), expected_nonce=NONCE_A),
                [],
                f"expected rejection when dropping index {drop_idx}",
            )

    def test_duplicate_part_rejected(self) -> None:
        frame = make_dense_8_plus_16_frame(nonce=NONCE_A)
        for dup_idx in (0, 1, 24):
            duplicated = list(frame)
            duplicated.insert(dup_idx, frame[dup_idx])
            self.assertEqual(
                mod.extract_e06_diag_bytes(wrap_logcat(duplicated), expected_nonce=NONCE_A),
                [],
                f"expected rejection when duplicating index {dup_idx}",
            )

    def test_out_of_order_parts_rejected(self) -> None:
        frame = make_dense_8_plus_16_frame(nonce=NONCE_A)
        swapped = list(frame)
        swapped[1], swapped[2] = swapped[2], swapped[1]
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(swapped), expected_nonce=NONCE_A), [])

        header_last = frame[1:] + [frame[0]]
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(header_last), expected_nonce=NONCE_A), [])

        reversed_tail = frame[:9] + list(reversed(frame[9:]))
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(reversed_tail), expected_nonce=NONCE_A), [])

    def test_interleaved_runs_and_foreign_run_parts_rejected(self) -> None:
        cur = make_dense_8_plus_16_frame(nonce=NONCE_A, outcome="FAIL")
        other = make_dense_8_plus_16_frame(nonce=NONCE_B, outcome="PASS")

        # Interleaved current + foreign runs -> zero output.
        interleaved: List[str] = []
        for c_line, o_line in zip(cur, other):
            interleaved.append(c_line)
            interleaved.append(o_line)
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(interleaved), expected_nonce=NONCE_A), [])

        # Foreign part before current frame -> zero output.
        self.assertEqual(
            mod.extract_e06_diag_bytes(wrap_logcat(other + cur), expected_nonce=NONCE_A),
            [],
        )

        # Single foreign part appended after current frame -> zero output.
        self.assertEqual(
            mod.extract_e06_diag_bytes(wrap_logcat(cur + [other[0]]), expected_nonce=NONCE_A),
            [],
        )

        # Two complete frames with the same nonce -> zero output (at most one frame).
        self.assertEqual(
            mod.extract_e06_diag_bytes(wrap_logcat(cur + cur), expected_nonce=NONCE_A),
            [],
        )

    def test_wrong_nonce_and_run_none_rejected(self) -> None:
        other_frame = make_dense_8_plus_16_frame(nonce=NONCE_B, outcome="PASS")
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(other_frame), expected_nonce=NONCE_A), [])

        none_frame = make_dense_8_plus_16_frame(nonce="none", outcome="PASS")
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(none_frame), expected_nonce=NONCE_A), [])
        # Even if caller passes expected_nonce="none", it must be rejected.
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(none_frame), expected_nonce="none"), [])
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(other_frame), expected_nonce=NONCE_B.upper()), [])

    def test_crc_off_by_one_and_bad_crc_rejected(self) -> None:
        frame = make_dense_8_plus_16_frame(nonce=NONCE_A)
        orig_crc = frame[0].rsplit("crc=", 1)[1]
        flipped_val = int(orig_crc, 16) ^ 1
        bad_crc = f"{flipped_val:08x}"
        mutated = [frame[0].replace(f"crc={orig_crc}", f"crc={bad_crc}")] + frame[1:]
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(mutated), expected_nonce=NONCE_A), [])

        # Uppercase CRC rejected.
        upper_crc = [frame[0].replace(f"crc={orig_crc}", f"crc={orig_crc.upper()}")] + frame[1:]
        if orig_crc != orig_crc.upper():
            self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(upper_crc), expected_nonce=NONCE_A), [])

        # Empty trace with non-zero CRC rejected.
        bad_empty = make_frame_payloads(
            nonce=NONCE_A,
            trace_state="NO_SERVICE_EVENT",
            timeline="UNKNOWN",
            head_records=[],
            tail_records=[],
            crc_override="00000001",
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(bad_empty), expected_nonce=NONCE_A), [])

    def test_raw_byte_line_splitting_rejects_smuggling_on_diag_channel(self) -> None:
        frame = make_frame_payloads(
            nonce=NONCE_A,
            head_records=[make_record(t=10, seq=1)],
        )
        # CRLF is accepted cleanly.
        crlf_raw = ("\r\n".join(f"I/OsraE06Trace: {p}" for p in frame) + "\r\n").encode("ascii")
        self.assertEqual(len(mod.extract_e06_diag_bytes(crlf_raw, expected_nonce=NONCE_A)), 2)

        # Bare CR, vertical tab, U+0085, U+2028, and non-ASCII bytes on diagnostic lines must fail closed.
        for bad_sep in (b"\r", b"\x0b", b"\x0c", b"\xc2\x85", b"\xe2\x80\xa8"):
            smuggled = (
                f"I/OsraE06Trace: {frame[0]}".encode("ascii")
                + bad_sep
                + f"I/OsraE06Trace: {frame[1]}\n".encode("ascii")
            )
            self.assertEqual(mod.extract_e06_diag_bytes(smuggled, expected_nonce=NONCE_A), [])

        # AL01_E06_DIAG smuggled on wrong log level or wrong tag invalidates extraction.
        wrong_level = (
            f"D/OsraE06Trace: {frame[0]}\nI/OsraE06Trace: {frame[0]}\nI/OsraE06Trace: {frame[1]}\n"
        ).encode("ascii")
        self.assertEqual(mod.extract_e06_diag_bytes(wrong_level, expected_nonce=NONCE_A), [])

        wrong_tag = (
            f"I/OtherTag: {frame[0]}\nI/OsraE06Trace: {frame[0]}\nI/OsraE06Trace: {frame[1]}\n"
        ).encode("ascii")
        self.assertEqual(mod.extract_e06_diag_bytes(wrong_tag, expected_nonce=NONCE_A), [])

    def test_schema_domain_and_canary_taint_controls(self) -> None:
        # Negative action ID rejected.
        bad_neg = make_frame_payloads(
            nonce=NONCE_A,
            head_records=[make_record(t=10, seq=1, ids="-1")],
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(bad_neg), expected_nonce=NONCE_A), [])

        # Unsorted or duplicate action IDs rejected.
        bad_unsorted = make_frame_payloads(
            nonce=NONCE_A,
            head_records=[make_record(t=10, seq=1, ids="524288+16")],
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(bad_unsorted), expected_nonce=NONCE_A), [])

        # 13 action IDs rejected.
        thirteen_ids = "+".join(str(i) for i in range(1, 14))
        bad_13 = make_frame_payloads(
            nonce=NONCE_A,
            head_records=[make_record(t=10, seq=1, ids=thirteen_ids)],
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(bad_13), expected_nonce=NONCE_A), [])

        # Int64 overflow in elapsedMs rejected.
        bad_i64 = make_frame_payloads(
            nonce=NONCE_A,
            elapsed_ms=mod.INT64_MAX + 1,
            head_records=[make_record(t=10, seq=1)],
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(bad_i64), expected_nonce=NONCE_A), [])

        # Wrong seq rejected.
        bad_seq = make_frame_payloads(
            nonce=NONCE_A,
            head_records=[make_record(t=10, seq=2)],
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(bad_seq), expected_nonce=NONCE_A), [])

        # Timeline mismatch rejected.
        bad_timeline = make_frame_payloads(
            nonce=NONCE_A,
            timeline="DISMISS_ACCEPTED_UNCONFIRMED_FOCUS",
            head_records=[make_record(t=10, seq=1, dismiss_returned=False, post_has_action15=True)],
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(bad_timeline), expected_nonce=NONCE_A), [])

        # Canary taint in any field rejected.
        canary = make_frame_payloads(
            nonce=NONCE_A,
            post_pkg="CANARY_SECRET_APP",
            head_records=[make_record(t=10, seq=1)],
        )
        self.assertEqual(mod.extract_e06_diag_bytes(wrap_logcat(canary), expected_nonce=NONCE_A), [])

    def test_failed_clear_plus_valid_earlier_pass_from_another_nonce_gives_zero_output(self) -> None:
        earlier_pass = wrap_logcat(make_dense_8_plus_16_frame(nonce=NONCE_B, outcome="PASS"))
        calls: List[List[str]] = []

        def fake_run(cmd: Sequence[str], **kwargs: object) -> subprocess.CompletedProcess:
            cmd_list = list(cmd)
            calls.append(cmd_list)
            if cmd_list[:3] == ["adb", "logcat", "-G"]:
                return subprocess.CompletedProcess(cmd_list, 0)
            if cmd_list[:4] == ["adb", "logcat", "-b", "main"] and "-c" in cmd_list:
                return subprocess.CompletedProcess(cmd_list, 1)  # clear failed!
            if cmd_list[:4] == ["adb", "logcat", "-b", "main"] and "-d" in cmd_list:
                return subprocess.CompletedProcess(cmd_list, 0, stdout=earlier_pass)
            return subprocess.CompletedProcess(cmd_list, 0)

        buf = io.StringIO()
        with mock.patch.object(mod.subprocess, "run", side_effect=fake_run), redirect_stdout(buf):
            rc = mod.run_with_e06_extraction(
                target_cmd=["./gradlew", ":app:connectedPlayDebugAndroidTest"],
                run_nonce=NONCE_A,
                inject_run_arg=True,
            )
        self.assertEqual(rc, 0)
        self.assertEqual(buf.getvalue(), "")
        self.assertIn(["adb", "logcat", "-G", "4M"], calls)
        self.assertIn(["adb", "logcat", "-b", "main", "-c"], calls)

    def test_inject_run_arg_generates_128bit_nonce_and_omits_it_from_stdout(self) -> None:
        captured_nonce: List[str] = []

        def fake_run(cmd: Sequence[str], **kwargs: object) -> subprocess.CompletedProcess:
            cmd_list = list(cmd)
            if cmd_list[0] == "./gradlew":
                injected = [a for a in cmd_list if a.startswith(mod.GRADLE_RUN_ARG_PREFIX)]
                self.assertEqual(len(injected), 1)
                nonce = injected[0][len(mod.GRADLE_RUN_ARG_PREFIX):]
                self.assertTrue(mod.is_valid_run_nonce(nonce))
                captured_nonce.append(nonce)
                return subprocess.CompletedProcess(cmd_list, 0)
            if "-d" in cmd_list:
                self.assertEqual(len(captured_nonce), 1)
                frame = make_dense_8_plus_16_frame(nonce=captured_nonce[0], outcome="PASS")
                return subprocess.CompletedProcess(cmd_list, 0, stdout=wrap_logcat(frame))
            return subprocess.CompletedProcess(cmd_list, 0)

        buf = io.StringIO()
        with mock.patch.object(mod.subprocess, "run", side_effect=fake_run), redirect_stdout(buf):
            rc = mod.run_with_e06_extraction(
                target_cmd=["./gradlew", ":app:connectedPlayDebugAndroidTest"],
                inject_run_arg=True,
            )
        self.assertEqual(rc, 0)
        lines = buf.getvalue().splitlines()
        self.assertEqual(len(lines), 25)
        self.assertEqual(len(captured_nonce), 1)
        self.assertNotIn(captured_nonce[0], buf.getvalue())
        self.assertNotIn("run=", buf.getvalue())

    def test_exit_codes_0_1_137_preserved_under_adb_extractor_and_stdout_failures(self) -> None:
        # Mutant M-CI-EXIT: any exit-code overwrite under adb/extractor/stdout error fails RED.
        failure_modes = [
            "adb_g_fail",
            "adb_c_fail",
            "adb_d_fail",
            "adb_timeout",
            "adb_missing",
            "extractor_exception",
            "broken_stdout",
        ]
        for target_rc, expected_rc in ((0, 0), (1, 1), (137, 137), (-9, 137)):
            for mode in failure_modes:
                def fake_run(
                    cmd: Sequence[str],
                    _target_rc: int = target_rc,
                    _mode: str = mode,
                    **kwargs: object,
                ) -> subprocess.CompletedProcess:
                    cmd_list = list(cmd)
                    if cmd_list[0] == "adb":
                        if _mode == "adb_missing":
                            raise FileNotFoundError("adb not found")
                        if _mode == "adb_timeout":
                            raise subprocess.TimeoutExpired(cmd_list, 15)
                        if _mode == "adb_g_fail" and "-G" in cmd_list:
                            return subprocess.CompletedProcess(cmd_list, 2)
                        if _mode == "adb_c_fail" and "-c" in cmd_list:
                            return subprocess.CompletedProcess(cmd_list, 2)
                        if _mode == "adb_d_fail" and "-d" in cmd_list:
                            return subprocess.CompletedProcess(cmd_list, 2, stdout=b"")
                        if "-d" in cmd_list:
                            frame = make_frame_payloads(
                                nonce=NONCE_A,
                                head_records=[make_record(t=10, seq=1)],
                            )
                            return subprocess.CompletedProcess(cmd_list, 0, stdout=wrap_logcat(frame))
                        return subprocess.CompletedProcess(cmd_list, 0)
                    return subprocess.CompletedProcess(cmd_list, _target_rc)

                with mock.patch.object(mod.subprocess, "run", side_effect=fake_run):
                    if mode == "extractor_exception":
                        with mock.patch.object(
                            mod, "extract_e06_diag_bytes", side_effect=RuntimeError("boom")
                        ):
                            rc = mod.run_with_e06_extraction(
                                target_cmd=["./gradlew", "task"],
                                run_nonce=NONCE_A,
                            )
                    elif mode == "broken_stdout":
                        broken = mock.MagicMock()
                        broken.write.side_effect = BrokenPipeError("broken pipe")
                        with mock.patch.object(mod.sys, "stdout", broken), mock.patch.object(
                            mod, "_silence_broken_stdout"
                        ) as silence_mock:
                            rc = mod.run_with_e06_extraction(
                                target_cmd=["./gradlew", "task"],
                                run_nonce=NONCE_A,
                            )
                            silence_mock.assert_called_once()
                    else:
                        buf = io.StringIO()
                        with redirect_stdout(buf):
                            rc = mod.run_with_e06_extraction(
                                target_cmd=["./gradlew", "task"],
                                run_nonce=NONCE_A,
                            )
                self.assertEqual(
                    rc,
                    expected_rc,
                    f"exit code mismatch for target_rc={target_rc} mode={mode}",
                )

    def test_real_subprocess_cli_preserves_0_1_137_when_adb_missing(self) -> None:
        for expected_rc in (0, 1, 137):
            proc = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT_PATH),
                    "--adb",
                    "definitely-missing-adb-binary-osra-161",
                    "--run-nonce",
                    NONCE_A,
                    "--",
                    sys.executable,
                    "-c",
                    f"import sys; sys.exit({expected_rc})",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, expected_rc)
            self.assertEqual(proc.stdout, "")

    def test_home_fallback_and_launcher_seen_records_accepted_and_invalid_rejected(self) -> None:
        records = [
            "role=H1 t=114 seq=1 slot=LOCK_FOCUS_LOST locked=true ringing=false postCallFocus=UNREADABLE",
            "role=H2 t=2380 seq=2 slot=HOME_FALLBACK locked=true ringing=false postCallHasAction15=false homeReturned=true postCallFocus=OTHER_APP",
            "role=H3 t=2420 seq=3 slot=LAUNCHER_SEEN locked=true ringing=false postCallFocus=OTHER_APP",
            "role=H4 t=2780 seq=4 slot=LOCK_FOCUS_REGAINED locked=true ringing=false postCallFocus=OWN_APP",
        ]
        crc = mod.compute_frame_crc32_hex(records)
        header = (
            f"I/OsraE06Trace: AL01_E06_DIAG v=1 run={NONCE_A} part=0/5 "
            "outcome=PASS openRequested=true elapsedMs=2780 traceState=EVENTS "
            "timeline=UNKNOWN postPkg=OWN_APP focus=LOCK_ACTIVITY focusedAppIsLock=true "
            "shadeVisibleInWm=false lockIsShowing=true lockStateActive=true "
            f"serviceRunning=true keyguardLocked=false headCount=4 droppedMiddle=0 tailCount=0 total=4 crc={crc}"
        )
        raw = "\n".join(
            [header]
            + [
                f"I/OsraE06Trace: AL01_E06_DIAG v=1 run={NONCE_A} part={i}/5 {rec}"
                for i, rec in enumerate(records, start=1)
            ]
        ).encode("utf-8")
        out = mod.extract_e06_diag_bytes(raw, expected_nonce=NONCE_A)
        self.assertEqual(len(out), 5)
        self.assertIn("slot=HOME_FALLBACK", out[2])
        self.assertIn("homeReturned=true", out[2])
        self.assertIn("slot=LAUNCHER_SEEN", out[3])
        self.assertIn("slot=LOCK_FOCUS_REGAINED", out[4])

        # Mutant / malformed token: homeReturned=maybe must reject the entire frame.
        bad_records = [
            records[0],
            records[1].replace("homeReturned=true", "homeReturned=maybe"),
            records[2],
            records[3],
        ]
        bad_crc = mod.compute_frame_crc32_hex(bad_records)
        bad_header = header.replace(f"crc={crc}", f"crc={bad_crc}")
        bad_raw = "\n".join(
            [bad_header]
            + [
                f"I/OsraE06Trace: AL01_E06_DIAG v=1 run={NONCE_A} part={i}/5 {rec}"
                for i, rec in enumerate(bad_records, start=1)
            ]
        ).encode("utf-8")
        self.assertEqual(mod.extract_e06_diag_bytes(bad_raw, expected_nonce=NONCE_A), [])

    def test_post_home_lock_raise_and_recheck_slots_accepted(self) -> None:
        # Mutant: drop POST_HOME_LOCK_RAISE / POST_HOME_RECHECK_* from ALLOWED_SLOTS -> fails RED.
        records = [
            "role=H1 t=114 seq=1 slot=LOCK_FOCUS_LOST locked=true ringing=false postCallFocus=UNREADABLE",
            "role=H2 t=2380 seq=2 slot=HOME_FALLBACK locked=true ringing=false postCallHasAction15=false homeReturned=true postCallFocus=OTHER_APP",
            "role=H3 t=2395 seq=3 slot=POST_HOME_LOCK_RAISE locked=true ringing=false postCallFocus=OTHER_APP",
            "role=H4 t=2595 seq=4 slot=POST_HOME_RECHECK_RAISE locked=true ringing=false postCallFocus=OTHER_APP",
            "role=H5 t=2845 seq=5 slot=POST_HOME_RECHECK_OK locked=true ringing=false postCallFocus=OWN_APP",
            "role=H6 t=2860 seq=6 slot=LOCK_FOCUS_REGAINED locked=true ringing=false postCallFocus=OWN_APP",
        ]
        crc = mod.compute_frame_crc32_hex(records)
        header = (
            f"I/OsraE06Trace: AL01_E06_DIAG v=1 run={NONCE_A} part=0/7 "
            "outcome=PASS openRequested=true elapsedMs=2860 traceState=EVENTS "
            "timeline=UNKNOWN postPkg=OWN_APP focus=LOCK_ACTIVITY focusedAppIsLock=true "
            "shadeVisibleInWm=false lockIsShowing=true lockStateActive=true "
            f"serviceRunning=true keyguardLocked=false headCount=6 droppedMiddle=0 tailCount=0 total=6 crc={crc}"
        )
        raw = "\n".join(
            [header]
            + [
                f"I/OsraE06Trace: AL01_E06_DIAG v=1 run={NONCE_A} part={i}/7 {rec}"
                for i, rec in enumerate(records, start=1)
            ]
        ).encode("utf-8")
        out = mod.extract_e06_diag_bytes(raw, expected_nonce=NONCE_A)
        self.assertEqual(len(out), 7)
        self.assertIn("slot=POST_HOME_LOCK_RAISE", out[3])
        self.assertIn("slot=POST_HOME_RECHECK_RAISE", out[4])
        self.assertIn("slot=POST_HOME_RECHECK_OK", out[5])


if __name__ == "__main__":
    unittest.main(verbosity=2)
