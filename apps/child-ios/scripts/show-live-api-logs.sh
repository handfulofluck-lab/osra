#!/usr/bin/env bash
# #1749: what the iPhone real-API job prints when it needs to explain itself. Never fails: it only reads.
#
#   show-live-api-logs.sh approve <approve.log> [pid]   the parent side of case 1 (live-api.mjs approve);
#                                                        with a pid, that background approver is then stopped
#   show-live-api-logs.sh api <api.log>           the API's log, without the noise that used to hide the cause
#
# The iPhone polls its pairing claim every two seconds and each poll is one 202 line. A plain `tail -n 200`
# of the API log held nothing else, so a failed run (main 7268e848, job 150443793736) did not name its
# cause. `api` prints the warnings and errors first, then the log without those polls, then their count.
set -u
mode="${1:-}"
file="${2:-}"
POLL='"route":"/v1/devices/pair/claims/:claimId/poll".*"statusCode":202'

case "$mode" in
  approve)
    echo "--- approve.log (the parent side of case 1)"
    if [ -s "$file" ]; then cat "$file"; else echo "(approve.log is missing or empty: the parent side wrote nothing)"; fi
    # Called from the step's EXIT trap: the approver must not outlive the step, and a trap that ends on a
    # failed `kill` (the approver has usually finished) would turn a passing step red under `bash -e`.
    if [ -n "${3:-}" ]; then kill "$3" 2>/dev/null || true; fi
    ;;
  api)
    if [ ! -f "$file" ]; then echo "--- API log: $file does not exist"; exit 0; fi
    echo "--- API warnings and errors (last 80)"
    grep -E '"level":(40|50|60)' "$file" | tail -n 80
    echo "--- API log without the claim polls answered 202 (last 300 lines)"
    grep -vE "$POLL" "$file" | tail -n 300
    echo "--- claim polls answered 202: $(grep -cE "$POLL" "$file")"
    ;;
  *)
    echo "usage: show-live-api-logs.sh approve|api <file>" >&2
    ;;
esac
exit 0
