#!/usr/bin/env python3
"""Closed-format multi-line CI extractor for Android Child AL01/E06 diagnostics.

Wraps the instrumentation Gradle invocation inside the Android emulator step:
1. Generates (or accepts) a 128-bit lowercase-hex run nonce and, when
   `--inject-run-arg` is passed, forwards it to Gradle via
   `-Pandroid.testInstrumentationRunnerArguments.e06Run=<hex>` without ever
   printing the nonce in the extracted report.
2. Best-effort resizes the emulator logcat buffer (`adb logcat -G 4M`) and
   clears the `main` logcat buffer (`adb logcat -b main -c`) before running the
   target command.
3. Runs the target command with inherited stdio and captures its exact exit
   code (preserving POSIX signal codes as `128 + signal`).
4. After the command completes (success or failure), reads `OsraE06Trace:I`
   entries via `adb logcat -b main -d -v tag -s OsraE06Trace:I`, splits raw
   bytes strictly on LF (allowing at most one trailing CR for CRLF), ignores
   ordinary unrelated log lines, validates every diagnostic line against the
   closed v=1 multi-line grammar, byte cap (<= 512 bytes by default), run
   nonce, strict part ordering (`0..n-1`), role/seq/count/timeline invariants,
   and IEEE CRC32 over the `role=` record payloads. Prints at most one complete
   current frame (with `run=<nonce>` omitted) or nothing at all.
5. Always exits with the exact target command exit code, even if `adb`, the
   extractor, or stdout fails or times out. Writes no files and emits no raw
   log lines.
"""

from __future__ import annotations

import argparse
import os
import re
import secrets
import subprocess
import sys
import zlib
from typing import Iterable, List, Optional, Sequence, Tuple

FRAME_PROTOCOL_VERSION = 1
MAX_FRAME_LINE_BYTES = 512
MAX_HEAD_CAPACITY = 8
MAX_TAIL_CAPACITY = 16
MAX_FRAME_PARTS = 1 + MAX_HEAD_CAPACITY + MAX_TAIL_CAPACITY  # 25
MAX_COLLAPSE_SCAN_NODES = 40
MAX_TRACE_ACTION_IDS = 12
DEFAULT_ADB_TIMEOUT_SEC = 15
LOGCAT_BUFFER_SIZE = "4M"
LOGCAT_TAG = "OsraE06Trace"
GRADLE_RUN_ARG_PREFIX = "-Pandroid.testInstrumentationRunnerArguments.e06Run="

# Kotlin numeric domain ceilings mirrored verbatim (non-negative Long / Int32).
INT32_MAX = 2_147_483_647
INT64_MAX = 9_223_372_036_854_775_807

# Canonical non-negative integer fragments (no leading zeros).
_NONNEG_LONG_RE = r"(?:0|[1-9][0-9]{0,18})"
_NONNEG_INT_RE = r"(?:0|[1-9][0-9]{0,9})"
_POS_INT_RE = r"[1-9][0-9]{0,9}"
_HEAD_COUNT_RE = r"[0-8]"
_TAIL_COUNT_RE = r"(?:0|[1-9]|1[0-6])"
_AREA_PCT_RE = r"(?:0|[1-9][0-9]?|100)"
_SCANNED_RE = r"(?:0|[1-9]|[1-3][0-9]|40)"
_ACTION_IDS_RE = r"(?:0|[1-9][0-9]{0,9}(?:\+[1-9][0-9]{0,9}){0,11})"
_TOTAL_PARTS_RE = r"(?:[1-9]|1[0-9]|2[0-5])"
_RECORD_PART_IDX_RE = r"(?:[1-9]|1[0-9]|2[0-4])"
_NONCE_HEX_RE = r"[0-9a-f]{32}"
_NONCE_OR_NONE_RE = r"(?:[0-9a-f]{32}|none)"
_CRC32_HEX_RE = r"[0-9a-f]{8}"

_VALID_NONCE_RE = re.compile(rf"^{_NONCE_HEX_RE}$", re.ASCII)

_LOGCAT_TAG_LINE_RE = re.compile(
    r"^I/OsraE06Trace\s*:\s+(?P<payload>AL01_E06_DIAG [^\r\n]+)$",
    re.ASCII,
)

_CLOSED_HEADER_RE = re.compile(
    rf"^AL01_E06_DIAG v={FRAME_PROTOCOL_VERSION} "
    rf"run=(?P<run>{_NONCE_OR_NONE_RE}) "
    rf"part=0/(?P<total_parts>{_TOTAL_PARTS_RE}) "
    r"(?P<after_part>"
    r"outcome=(?P<outcome>PASS|FAIL) "
    r"openRequested=(?P<open_requested>true|false) "
    rf"elapsedMs=(?P<elapsed_ms>{_NONNEG_LONG_RE}) "
    r"traceState=(?P<trace_state>SERVICE_UNBOUND|NO_SERVICE_EVENT|EVENTS) "
    r"timeline=(?P<timeline>UNKNOWN|DISMISS_ACCEPTED_UNCONFIRMED_FOCUS|DISMISS_REFUSED_POST_PRESENT) "
    r"postPkg=(?P<post_pkg>OWN_APP|SYSTEMUI|OTHER|UNKNOWN) "
    r"focus=(?P<focus>LOCK_ACTIVITY|SYSTEMUI_SHADE|SYSTEMUI_OTHER|OTHER_APP|UNKNOWN) "
    r"focusedAppIsLock=(?P<focused_app_is_lock>true|false|null) "
    r"shadeVisibleInWm=(?P<shade_visible>true|false|null) "
    r"lockIsShowing=(?P<lock_is_showing>true|false) "
    r"lockStateActive=(?P<lock_state_active>true|false) "
    r"serviceRunning=(?P<service_running>true|false) "
    r"keyguardLocked=(?P<keyguard_locked>true|false|null) "
    rf"headCount=(?P<head_count>{_HEAD_COUNT_RE}) "
    rf"droppedMiddle=(?P<dropped_middle>{_NONNEG_INT_RE}) "
    rf"tailCount=(?P<tail_count>{_TAIL_COUNT_RE}) "
    rf"total=(?P<total>{_NONNEG_INT_RE}) "
    rf"crc=(?P<crc>{_CRC32_HEX_RE})"
    r")$",
    re.ASCII,
)

_CLOSED_RECORD_LINE_RE = re.compile(
    rf"^AL01_E06_DIAG v={FRAME_PROTOCOL_VERSION} "
    rf"run=(?P<run>{_NONCE_OR_NONE_RE}) "
    rf"part=(?P<part_idx>{_RECORD_PART_IDX_RE})/(?P<total_parts>{_TOTAL_PARTS_RE}) "
    r"(?P<role_payload>"
    r"role=(?P<role>H[1-8]|T(?:[1-9]|1[0-6])) "
    r"(?P<record_body>[^\r\n]+)"
    r")$",
    re.ASCII,
)

_CLOSED_RECORD_RE = re.compile(
    rf"^t=(?P<t>{_NONNEG_LONG_RE}) "
    rf"seq=(?P<seq>{_POS_INT_RE}) "
    r"slot=(?P<slot>LOCK_FOCUS_LOST|TRIGGER_WINDOW_STATE|TRIGGER_RING_END|PULSE_STATE|PULSE_CONTENT|PULSE_LATE|PULSE_TAIL|PULSE_FINAL|FOLLOWUP|RESYNC_EXPAND|RESYNC_DISMISS|PANEL_COLLAPSE|HOME_FALLBACK|POST_HOME_LOCK_RAISE|POST_HOME_RECHECK_OK|POST_HOME_RECHECK_RAISE|LAUNCHER_SEEN|LOCK_FOCUS_REGAINED) "
    r"locked=(?P<locked>true|false) "
    r"ringing=(?P<ringing>true|false)"
    r"(?: dismissReturned=(?P<dismiss_returned>true|false))?"
    r"(?: postCallHasAction15=(?P<post_has_action15>true|false))?"
    r"(?: expandReturned=(?P<expand_returned>true|false))?"
    r"(?: homeReturned=(?P<home_returned>true|false))?"
    r"(?: postCallFocus=(?P<post_focus>OWN_APP|SYSTEMUI_SYSTEM|OTHER_APP|OTHER_SYSTEM|UNREADABLE))?"
    r"(?: panel=(?P<panel>NO_WINDOW|NO_ROOT|NOT_SHADE|NO_MARKER|NOT_TARGET|COLLAPSED|REFUSED)"
    r"(?: offers=(?P<offers>true|false))?"
    rf"(?: areaPct=(?P<area_pct>{_AREA_PCT_RE}))?"
    rf"(?: scanned=(?P<scanned>{_SCANNED_RE}))?"
    rf" ids=(?P<ids>{_ACTION_IDS_RE}))?$",
    re.ASCII,
)


def is_valid_run_nonce(nonce: Optional[str]) -> bool:
    return isinstance(nonce, str) and _VALID_NONCE_RE.fullmatch(nonce) is not None


def _is_printable_ascii_str(text: str) -> bool:
    return all(0x20 <= ord(ch) <= 0x7E for ch in text)


def _is_printable_ascii_bytes(data: bytes) -> bool:
    return all(0x20 <= b <= 0x7E for b in data)


def _parse_optional_bool(token: Optional[str]) -> Optional[bool]:
    if token is None:
        return None
    return token == "true"


def compute_frame_crc32_hex(role_prefixed_records: Sequence[str]) -> str:
    """IEEE 802.3 CRC32 over ASCII record lines starting at `role=`, joined by LF."""
    if not role_prefixed_records:
        return "00000000"
    payload = "\n".join(role_prefixed_records).encode("ascii")
    return f"{zlib.crc32(payload) & 0xFFFFFFFF:08x}"


def _validate_record_body(
    record_body: str,
    expected_seq: int,
) -> Optional[Tuple[Optional[bool], Optional[bool]]]:
    match = _CLOSED_RECORD_RE.fullmatch(record_body)
    if match is None:
        return None
    t_val = int(match.group("t"))
    if t_val > INT64_MAX:
        return None
    seq = int(match.group("seq"))
    if seq > INT32_MAX or seq != expected_seq:
        return None
    ids_str = match.group("ids")
    if ids_str is not None and ids_str != "0":
        id_tokens = ids_str.split("+")
        if len(id_tokens) > MAX_TRACE_ACTION_IDS:
            return None
        prev = 0
        for tok in id_tokens:
            val = int(tok)
            if val <= prev or val > INT32_MAX:
                return None
            prev = val
    return (
        _parse_optional_bool(match.group("dismiss_returned")),
        _parse_optional_bool(match.group("post_has_action15")),
    )


def _validate_timeline_consistency(
    timeline: str,
    dropped_middle: int,
    visible_facts: Sequence[Tuple[Optional[bool], Optional[bool]]],
) -> bool:
    vis_any_dismiss = any(d is not None for d, _ in visible_facts)
    vis_any_accepted = any(d is True for d, _ in visible_facts)
    vis_any_refused_unconfirmed = any(
        d is False and a15 is not True for d, a15 in visible_facts
    )
    if dropped_middle == 0:
        if not vis_any_dismiss:
            expected = "UNKNOWN"
        elif vis_any_accepted:
            expected = "DISMISS_ACCEPTED_UNCONFIRMED_FOCUS"
        elif not vis_any_refused_unconfirmed:
            expected = "DISMISS_REFUSED_POST_PRESENT"
        else:
            expected = "UNKNOWN"
        return timeline == expected

    # dropped_middle > 0: visible facts still constrain impossible timeline classes.
    if vis_any_accepted and timeline != "DISMISS_ACCEPTED_UNCONFIRMED_FOCUS":
        return False
    if vis_any_refused_unconfirmed and timeline == "DISMISS_REFUSED_POST_PRESENT":
        return False
    return True


def validate_diag_frame(
    payloads: Sequence[str],
    expected_nonce: str,
    max_line_bytes: int = MAX_FRAME_LINE_BYTES,
) -> List[str]:
    """Validate one complete, ordered, nonce-matched, CRC32-verified frame.

    Returns the sanitized report lines (with `run=<nonce>` omitted) iff every
    invariant holds; otherwise returns `[]`.
    """
    if not is_valid_run_nonce(expected_nonce) or max_line_bytes < 0 or not payloads:
        return []
    if len(payloads) > MAX_FRAME_PARTS:
        return []

    for payload in payloads:
        if not payload or not _is_printable_ascii_str(payload):
            return []
        if len(payload) > max_line_bytes:
            return []

    header_match = _CLOSED_HEADER_RE.fullmatch(payloads[0])
    if header_match is None:
        return []
    if header_match.group("run") != expected_nonce:
        return []

    total_parts = int(header_match.group("total_parts"))
    if total_parts != len(payloads) or total_parts < 1 or total_parts > MAX_FRAME_PARTS:
        return []

    elapsed_ms = int(header_match.group("elapsed_ms"))
    trace_state = header_match.group("trace_state")
    timeline = header_match.group("timeline")
    head_count = int(header_match.group("head_count"))
    dropped_middle = int(header_match.group("dropped_middle"))
    tail_count = int(header_match.group("tail_count"))
    total = int(header_match.group("total"))
    header_crc = header_match.group("crc")
    after_part = header_match.group("after_part")

    if elapsed_ms > INT64_MAX or dropped_middle > INT32_MAX or total > INT32_MAX:
        return []
    if head_count > MAX_HEAD_CAPACITY or tail_count > MAX_TAIL_CAPACITY:
        return []
    if total_parts != 1 + head_count + tail_count:
        return []
    if head_count + dropped_middle + tail_count != total:
        return []

    if trace_state in ("SERVICE_UNBOUND", "NO_SERVICE_EVENT"):
        if (
            total != 0
            or head_count != 0
            or dropped_middle != 0
            or tail_count != 0
            or timeline != "UNKNOWN"
        ):
            return []
    else:
        if total == 0 or head_count == 0:
            return []
        if tail_count > 0 and head_count != MAX_HEAD_CAPACITY:
            return []
        if dropped_middle > 0 and (
            head_count != MAX_HEAD_CAPACITY or tail_count != MAX_TAIL_CAPACITY
        ):
            return []

    role_payloads: List[str] = []
    record_facts: List[Tuple[Optional[bool], Optional[bool]]] = []
    for idx in range(1, total_parts):
        rec_match = _CLOSED_RECORD_LINE_RE.fullmatch(payloads[idx])
        if rec_match is None:
            return []
        if rec_match.group("run") != expected_nonce:
            return []
        if int(rec_match.group("part_idx")) != idx:
            return []
        if int(rec_match.group("total_parts")) != total_parts:
            return []

        if idx <= head_count:
            expected_role = f"H{idx}"
            expected_seq = idx
        else:
            tail_index = idx - head_count
            expected_role = f"T{tail_index}"
            expected_seq = head_count + dropped_middle + tail_index

        if rec_match.group("role") != expected_role:
            return []

        facts = _validate_record_body(rec_match.group("record_body"), expected_seq=expected_seq)
        if facts is None:
            return []
        role_payloads.append(rec_match.group("role_payload"))
        record_facts.append(facts)

    if not _validate_timeline_consistency(timeline, dropped_middle, record_facts):
        return []

    computed_crc = compute_frame_crc32_hex(role_payloads)
    if computed_crc != header_crc:
        return []

    # Strip `run=<nonce>` so the nonce never appears in the extracted report.
    report: List[str] = [
        f"AL01_E06_DIAG v={FRAME_PROTOCOL_VERSION} part=0/{total_parts} {after_part}"
    ]
    for idx, role_payload in enumerate(role_payloads, start=1):
        report.append(
            f"AL01_E06_DIAG v={FRAME_PROTOCOL_VERSION} part={idx}/{total_parts} {role_payload}"
        )

    if any(expected_nonce in line for line in report):
        return []

    return report


def _is_diag_channel_bytes(raw_line: bytes) -> bool:
    return b"OsraE06Trace" in raw_line or b"AL01_E06_DIAG" in raw_line


def _is_diag_channel_str(line: str) -> bool:
    return "OsraE06Trace" in line or "AL01_E06_DIAG" in line


def extract_e06_diag_bytes(
    raw_bytes: bytes,
    expected_nonce: str,
    max_line_bytes: int = MAX_FRAME_LINE_BYTES,
) -> List[str]:
    """Split raw bytes strictly on LF (allowing one trailing CR) and extract one frame.

    Ordinary unrelated log lines are ignored. Any malformed, non-ASCII, oversized,
    foreign-run, `run=none`, duplicate, missing, out-of-order, or CRC-mismatched
    diagnostic line invalidates the entire extraction (`[]`).
    """
    if not is_valid_run_nonce(expected_nonce) or max_line_bytes < 0:
        return []

    diag_payloads: List[str] = []
    for raw_line in raw_bytes.split(b"\n"):
        if raw_line.endswith(b"\r"):
            raw_line = raw_line[:-1]
        if not raw_line:
            continue
        if not _is_diag_channel_bytes(raw_line):
            continue
        if not _is_printable_ascii_bytes(raw_line):
            return []
        line = raw_line.decode("ascii")
        tag_match = _LOGCAT_TAG_LINE_RE.fullmatch(line)
        if tag_match is None:
            return []
        payload = tag_match.group("payload")
        if len(payload) > max_line_bytes:
            return []
        diag_payloads.append(payload)

    return validate_diag_frame(
        diag_payloads,
        expected_nonce=expected_nonce,
        max_line_bytes=max_line_bytes,
    )


def extract_e06_diag_lines(
    logcat_lines: Iterable[str],
    expected_nonce: str,
    max_line_bytes: int = MAX_FRAME_LINE_BYTES,
) -> List[str]:
    """Extract at most one complete validated frame from line strings."""
    if not is_valid_run_nonce(expected_nonce) or max_line_bytes < 0:
        return []

    diag_payloads: List[str] = []
    for raw_line in logcat_lines:
        line = raw_line[:-1] if raw_line.endswith("\n") else raw_line
        if line.endswith("\r"):
            line = line[:-1]
        if not line:
            continue
        if not _is_diag_channel_str(line):
            continue
        if not _is_printable_ascii_str(line):
            return []
        tag_match = _LOGCAT_TAG_LINE_RE.fullmatch(line)
        if tag_match is None:
            return []
        payload = tag_match.group("payload")
        if len(payload) > max_line_bytes:
            return []
        diag_payloads.append(payload)

    return validate_diag_frame(
        diag_payloads,
        expected_nonce=expected_nonce,
        max_line_bytes=max_line_bytes,
    )


def _configure_logcat_buffer(adb_cmd: Sequence[str], timeout_sec: int) -> bool:
    try:
        res = subprocess.run(
            [*adb_cmd, "logcat", "-G", LOGCAT_BUFFER_SIZE],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout_sec,
            check=False,
        )
        return res.returncode == 0
    except Exception:
        return False


def _clear_logcat(adb_cmd: Sequence[str], timeout_sec: int) -> bool:
    try:
        res = subprocess.run(
            [*adb_cmd, "logcat", "-b", "main", "-c"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout_sec,
            check=False,
        )
        return res.returncode == 0
    except Exception:
        return False


def _read_and_extract_logcat(
    adb_cmd: Sequence[str],
    expected_nonce: str,
    max_line_bytes: int,
    timeout_sec: int,
) -> List[str]:
    try:
        res = subprocess.run(
            [*adb_cmd, "logcat", "-b", "main", "-d", "-v", "tag", "-s", f"{LOGCAT_TAG}:I"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=timeout_sec,
            check=False,
        )
        if res.returncode != 0 or not res.stdout:
            return []
        return extract_e06_diag_bytes(
            res.stdout,
            expected_nonce=expected_nonce,
            max_line_bytes=max_line_bytes,
        )
    except Exception:
        return []


def _silence_broken_stdout() -> None:
    """Redirect a broken stdout fd to os.devnull so CPython shutdown flush cannot exit 120."""
    try:
        stdout_fd = sys.stdout.fileno()
    except Exception:
        return
    try:
        devnull_fd = os.open(os.devnull, os.O_WRONLY)
    except OSError:
        return
    try:
        os.dup2(devnull_fd, stdout_fd)
    except OSError:
        pass
    finally:
        try:
            os.close(devnull_fd)
        except OSError:
            pass
    try:
        sys.stdout.flush()
    except Exception:
        pass


def _emit_records_safely(records: Sequence[str]) -> None:
    if not records:
        return
    failed = False
    for record in records:
        try:
            sys.stdout.write(record + "\n")
        except Exception:
            failed = True
            break
    if not failed:
        try:
            sys.stdout.flush()
        except Exception:
            failed = True
    if failed:
        _silence_broken_stdout()


def run_with_e06_extraction(
    target_cmd: Sequence[str],
    adb_cmd: Sequence[str] = ("adb",),
    run_nonce: Optional[str] = None,
    inject_run_arg: bool = False,
    max_line_bytes: int = MAX_FRAME_LINE_BYTES,
    adb_timeout_sec: int = DEFAULT_ADB_TIMEOUT_SEC,
) -> int:
    effective_nonce = secrets.token_hex(16) if run_nonce is None else run_nonce
    nonce_valid = is_valid_run_nonce(effective_nonce)

    # Best-effort buffer sizing + clear before target command; failures never alter exit code.
    _configure_logcat_buffer(adb_cmd, timeout_sec=adb_timeout_sec)
    _clear_logcat(adb_cmd, timeout_sec=adb_timeout_sec)

    exec_cmd = list(target_cmd)
    if inject_run_arg and nonce_valid:
        exec_cmd.append(f"{GRADLE_RUN_ARG_PREFIX}{effective_nonce}")

    try:
        proc = subprocess.run(exec_cmd, check=False)
        rc = proc.returncode if proc.returncode >= 0 else 128 + (-proc.returncode)
    except OSError:
        rc = 127

    if nonce_valid:
        try:
            lines = _read_and_extract_logcat(
                adb_cmd=adb_cmd,
                expected_nonce=effective_nonce,
                max_line_bytes=max_line_bytes,
                timeout_sec=adb_timeout_sec,
            )
            _emit_records_safely(lines)
        except Exception:
            pass

    return rc


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run Android instrumentation command and emit one validated AL01_E06_DIAG frame."
    )
    parser.add_argument(
        "--run-nonce",
        default=None,
        help="Optional 32-lowercase-hex 128-bit run nonce (auto-generated if omitted).",
    )
    parser.add_argument(
        "--inject-run-arg",
        action="store_true",
        help="Append -Pandroid.testInstrumentationRunnerArguments.e06Run=<nonce> to the target command.",
    )
    parser.add_argument(
        "--max-line-bytes",
        type=int,
        default=MAX_FRAME_LINE_BYTES,
        help="Maximum allowed diagnostic payload line length in bytes (default: 512).",
    )
    parser.add_argument(
        "--adb",
        default="adb",
        help="Path to adb executable (default: adb).",
    )
    parser.add_argument(
        "--adb-timeout",
        type=int,
        default=DEFAULT_ADB_TIMEOUT_SEC,
        help="Timeout in seconds for adb logcat commands.",
    )
    parser.add_argument(
        "cmd",
        nargs=argparse.REMAINDER,
        help="Target command to run after '--'.",
    )
    args = parser.parse_args(argv)
    target_cmd = list(args.cmd)
    if target_cmd and target_cmd[0] == "--":
        target_cmd = target_cmd[1:]
    if not target_cmd:
        return 2
    return run_with_e06_extraction(
        target_cmd=target_cmd,
        adb_cmd=(args.adb,),
        run_nonce=args.run_nonce,
        inject_run_arg=args.inject_run_arg,
        max_line_bytes=args.max_line_bytes,
        adb_timeout_sec=max(1, args.adb_timeout),
    )


if __name__ == "__main__":
    raise SystemExit(main())
