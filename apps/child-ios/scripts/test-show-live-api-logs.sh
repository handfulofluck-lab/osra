#!/usr/bin/env bash
# #1749: fixtures for show-live-api-logs.sh. Run: bash apps/child-ios/scripts/test-show-live-api-logs.sh
# Mutant: drop the `grep -vE "$POLL"` filter (plain tail) and the "cause survives 500 polls" row fails.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { # name, haystack, needle, want (present|absent)
  if grep -qF -- "$3" <<<"$2"; then got=present; else got=absent; fi
  if [ "$got" = "$4" ]; then echo "ok   $1"; else echo "FAIL $1: \"$3\" is $got, expected $4"; fails=$((fails + 1)); fi
}

poll='{"level":30,"method":"POST","route":"/v1/devices/pair/claims/:claimId/poll","url":"/v1/devices/pair/claims/x/poll","statusCode":202,"msg":"request completed"}'
{
  echo '{"level":30,"route":"/v1/auth/login","statusCode":200,"msg":"request completed"}'
  echo '{"level":50,"route":"/v1/family/children","err":{"message":"Transaction already closed"},"msg":"request errored"}'
  echo 'Transaction API error: Transaction already closed'
  for _ in $(seq 1 500); do echo "$poll"; done
  echo '{"level":40,"method":"POST","route":"/v1/devices/pair/claims/:claimId/poll","statusCode":404,"msg":"request completed"}'
} > "$tmp/api.log"

out="$(bash "$here/show-live-api-logs.sh" api "$tmp/api.log")"
check "the cause survives 500 polls" "$out" 'Transaction already closed' present
check "the plain-text error line is kept" "$out" 'Transaction API error' present
check "the 202 polls are left out" "$out" '"statusCode":202' absent
check "a poll that was not 202 is kept" "$out" '"statusCode":404' present
check "the polls are counted" "$out" 'claim polls answered 202: 500' present
check "an ordinary request is kept" "$out" '/v1/auth/login' present

echo 'live-api: gave up: no claim was allowed within 600 s' > "$tmp/approve.log"
out="$(bash "$here/show-live-api-logs.sh" approve "$tmp/approve.log")"
check "approve.log is printed" "$out" 'gave up: no claim was allowed' present
out="$(bash "$here/show-live-api-logs.sh" approve "$tmp/none.log")"
check "a missing approve.log is said, not an error" "$out" 'missing or empty' present
: > "$tmp/empty.log"
out="$(bash "$here/show-live-api-logs.sh" approve "$tmp/empty.log")"
check "an empty approve.log is said" "$out" 'missing or empty' present
# As the step's EXIT trap uses it, under `bash -e`: a passing step stays passing when the approver has already
# finished, a failing step keeps its failure, and a still-running approver is stopped.
if bash -e -o pipefail -c 'sleep 0 & A=$!; wait "$A"; trap "bash \"$0\" approve \"$1\" \"$A\" > /dev/null" EXIT; true' "$here/show-live-api-logs.sh" "$tmp/approve.log"; then
  echo "ok   a finished approver does not turn a passing step red"
else
  echo "FAIL a finished approver turned a passing step red"; fails=$((fails + 1))
fi
if bash -e -o pipefail -c 'sleep 0 & A=$!; trap "bash \"$0\" approve \"$1\" \"$A\" > /dev/null" EXIT; false' "$here/show-live-api-logs.sh" "$tmp/approve.log"; then
  echo "FAIL a failing step came out green"; fails=$((fails + 1))
else
  echo "ok   a failing step keeps its failure"
fi
sleep 30 &
runner=$!
bash "$here/show-live-api-logs.sh" approve "$tmp/approve.log" "$runner" > /dev/null
sleep 0.2
if kill -0 "$runner" 2>/dev/null; then echo "FAIL a running approver was left running"; kill "$runner"; fails=$((fails + 1)); else echo "ok   a running approver is stopped"; fi
out="$(bash "$here/show-live-api-logs.sh" api "$tmp/none.log")"
check "a missing API log is said, not an error" "$out" 'does not exist' present
: > "$tmp/quiet.log"
if bash "$here/show-live-api-logs.sh" api "$tmp/quiet.log" > /dev/null; then echo "ok   an empty API log still exits 0"; else echo "FAIL an empty API log exits non-zero"; fails=$((fails + 1)); fi

[ "$fails" -eq 0 ] && echo "show-live-api-logs: all rows passed" || { echo "show-live-api-logs: $fails row(s) failed"; exit 1; }
