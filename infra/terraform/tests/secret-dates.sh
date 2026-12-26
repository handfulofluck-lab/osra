#!/usr/bin/env bash
# CI check for lib/secret-dates.sh: an old stored value is found by its date, before a start.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../lib/secret-dates.sh
. "$here/lib/secret-dates.sh"

lines() { # lines <database-url date>: every value written 15 Nov 06:50 UAE except database-url
  secret_rule_dates | while read -r n _; do
    d=2026-11-15T06:50:01.515000+04:00
    [ "$n" = database-url ] && d=$1
    printf 'osra-production/%s\t%s\r\n' "$n" "$d"
  done
}
fail() { echo "$1" >&2; exit 1; }

lines 2026-12-26T14:00:00+04:00 | check_secret_dates >/dev/null || fail "fresh values were refused"
# The real dates of 26 Dec 2026, when the start failed.
if out=$(lines 2026-11-15T06:51:31.914000+04:00 | check_secret_dates 2>&1); then fail "the 15 Nov database-url passed"; fi
case "$out" in *"database-url: written 2026-11-15"*) ;; *) fail "the message does not name database-url: $out" ;; esac
[ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ] || fail "more than one value was named: $out"
if lines 2026-12-26T14:00:00+04:00 | grep -v vault-key | check_secret_dates 2>/dev/null >&2; then fail "a missing value passed"; fi
if lines None | check_secret_dates 2>/dev/null >&2; then fail "a value without a date passed"; fi
if check_secret_dates </dev/null 2>/dev/null >&2; then fail "an empty answer passed"; fi
echo "secret dates: ok"
