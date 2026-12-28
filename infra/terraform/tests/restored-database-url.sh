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
echo "terraform $*" >>"$CALLS"
case "${*: -1}" in
  allowed_account_id) echo 000000000000 ;;
  rds_identifier) echo x-postgres-r1 ;;
  rds_endpoint) echo "${ENDPOINT-x-postgres-r1.abc.example:5432}" ;;
  region) echo "${REGION-eu-central-1}" ;;
  database_url_secret_arn) echo "${TARGET-$ARN}" ;;
  *) echo "${*: -1}" ;;
esac
STUB
cat >"$work/bin/aws" <<'STUB'
#!/usr/bin/env bash
echo "aws $*" >>"$CALLS"
all="$*"
case "$all" in
  *assume-role*) echo id key token ;;
  *get-caller-identity*) echo 000000000000 ;;
  *describe-secret*ARN,Name*) [ -z "${KNOWN_FAILS:-}" ] || exit 1; printf '%s\r\n' "${KNOWN-$ARN	osra-production/database-url}" ;;
  *describe-secret*) echo AWSCURRENT ;;
  *describe-db-instances*) printf '%s\t%s\r\n' "${STATUS-available}" "${LIVE-x-postgres-r1.abc.example}" ;;
  *get-secret-value*database-url*) printf '%s\r\n' "${READ_BACK-$(cat "$WRITTEN")}" ;;
  *get-secret-value*) printf '%s\r\n' "${PASSWORD-$PW}" ;;
  *put-secret-value*) cat "${all##*file://}" >"$WRITTEN" ;;
esac
STUB
chmod +x "$work"/bin/*
P=arn:aws:secretsmanager:eu-central-1:000000000000:secret
export ARN=$P:osra-production/database-url-AbC123
export PW=storedPasswordOfFortySigns00000000000000
run() { # run "<arguments>" [VAR=value]
  : >"$work/calls"
  # shellcheck disable=SC2086
  env PATH="$work/bin:$PATH" CALLS="$work/calls" WRITTEN="$work/written" AWS_PROFILE=example "${@:2}" \
    bash "$here/production-secrets.sh" $1 >"$work/out" 2>&1
}
puts() { grep -c put-secret-value "$work/calls" || true; }

run --database-url || fail "it failed: $(cat "$work/out")"
[ "$(puts)" = 1 ] || fail "not exactly one value was written: $(cat "$work/out")"
grep put-secret-value "$work/calls" | grep -q -- "--secret-id $ARN " || fail "another value was written: $(cat "$work/out")"
grep -q "^postgresql://osra_api:$PW@x-postgres-r1.abc.example:5432/osra?" "$work/written" || fail "the new address or the stored password is missing"
if grep -q elasticache "$work/calls"; then fail "the cache was touched"; fi
if grep -q "$PW" "$work/out"; then fail "the password was printed"; fi

# Two options, or an unknown one: stop before anything is read.
for args in "--rotate-all --database-url" "--database-url --rotate-all" "--database-url x" "x"; do
  if run "$args"; then fail "accepted: $args"; fi
  [ ! -s "$work/calls" ] || fail "something was called with: $args"
done
# Bad input: stop before the write.
stops() { # stops <reason> VAR=value
  if run --database-url "$2"; then fail "accepted: $2"; fi
  grep -q "$1" "$work/out" || fail "stopped for another reason with $2: $(cat "$work/out")"
  [ "$(puts)" = 0 ] || fail "written in spite of $2"
}
address="database address is not the one"
stops "$address" ENDPOINT=
stops "$address" ENDPOINT=None
stops "$address" ENDPOINT=x-postgres.abc.example:5432
stops "$address" LIVE=x-postgres.abc.example
stops "$address" LIVE=None
stops "$address" STATUS=creating
for bad in "" None null short; do stops "no usable api-db-password" PASSWORD="$bad"; done
for bad in "" None null vault_key_secret_arn fcm_service_account_secret_arn apns_key_p8_secret_arn demo_password_secret_arn \
  $P:osra-production/{vault-key,jwt-secret,api-db-password,redis-url,fcm-service-account,apns-key-p8,demo-password,other}-AbC123 \
  $P:osra-staging/database-url-AbC123 $P:osra-production/database-url $P:osra-production/database-url-old-AbC123 "$ARN $ARN" \
  "${ARN/000000000000/111111111111}" "${ARN/eu-central-1/eu-north-1}"; do
  stops "is not osra-production/database-url in this account and region" TARGET="$bad"
done
stops "is not osra-production/database-url in this account and region" REGION=
for bad in "" None "$ARN	osra-production/vault-key" "$P:osra-production/vault-key-AbC123	osra-production/database-url"; do
  stops "AWS does not know" KNOWN="$bad"
done
stops "AWS does not know" KNOWN_FAILS=yes
if run --database-url READ_BACK=other; then fail "a wrong value read back was accepted"; fi
echo "restored database url: ok"
