#!/usr/bin/env bash
# CI check for `production-secrets.sh --database-url`: after a restore only the database's address is written again.
# Any other value, the vault key above all, must stay as it is. Stand-ins for terraform and aws, no AWS call.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "$1" >&2; exit 1; }
mkdir "$work/bin"
cat >"$work/bin/terraform" <<'STUB'
#!/usr/bin/env bash
case "${*: -1}" in
  allowed_account_id) echo 000000000000 ;;
  rds_endpoint) echo new.example:5432 ;;
  *) echo "${*: -1}" ;;
esac
STUB
cat >"$work/bin/aws" <<'STUB'
#!/usr/bin/env bash
echo "aws $*" >>"$CALLS"
case "$*" in
  *assume-role*) echo id key token ;;
  *get-caller-identity*) echo 000000000000 ;;
  *describe-secret*) echo AWSCURRENT ;;
  *get-secret-value*) echo stored ;;
  *put-secret-value*) all="$*"; cat "${all##*file://}" >"$WRITTEN" ;;
esac
STUB
chmod +x "$work"/bin/*
env PATH="$work/bin:$PATH" CALLS="$work/calls" WRITTEN="$work/written" AWS_PROFILE=example \
  bash "$here/production-secrets.sh" --database-url >"$work/out" 2>&1 || fail "it failed: $(cat "$work/out")"
[ "$(grep -c put-secret-value "$work/calls")" = 1 ] || fail "not exactly one value was written: $(cat "$work/out")"
grep put-secret-value "$work/calls" | grep -q database_url_secret_arn || fail "another value was written: $(cat "$work/out")"
grep -q '^postgresql://osra_api:stored@new.example:5432/' "$work/written" || fail "the new address or the stored password is missing"
if grep -q elasticache "$work/calls"; then fail "the cache was touched"; fi
if grep -q stored "$work/out"; then fail "the password was printed"; fi
echo "restored database url: ok"
