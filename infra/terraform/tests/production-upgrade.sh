#!/usr/bin/env bash
# CI check for up.sh's production upgrade: the task that migrates gets the new image too (#637).
# Runs a copy of up.sh with stand-ins for terraform and aws. No AWS call.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "$1" >&2; exit 1; }

mkdir -p "$work"/{bin,base,env,backend,lib}
cp "$here/up.sh" "$work/"
touch "$work"/{base,env}/production.tfvars "$work"/backend/production-{base,env}.hcl
echo 'agent_assume_production_role() { echo "id key token"; }' >"$work/lib/agent-source-identity.sh"
cat >"$work/bin/terraform" <<'STUB'
#!/usr/bin/env bash
echo "terraform $*" >>"$CALLS"
case "$*" in
  *" show "*) printf '%b' "${PLAN:-}" ;;
  *"state list"*) echo "${STATE-aws_ecs_service.api}"; exit "${STATE_EXIT:-0}" ;;
  *"output -raw db_admin_task_definition_arn"*) [ -z "${NO_DB_ADMIN:-}" ] && echo db_admin_task_definition_arn ;;
  *"output -raw allowed_account_id"*) echo 000000000000 ;;
  *"output -raw "*) echo "${*: -1}" ;;
esac
STUB
cat >"$work/bin/aws" <<'STUB'
#!/usr/bin/env bash
echo "aws $*" >>"$CALLS"
case "$*" in
  *get-caller-identity*) echo 000000000000 ;;
  *"--task-definition db_admin_task_definition_arn"*) echo "$DB_ADMIN_IMAGE" ;;
  *"--task-definition task_definition_arn"*) echo "${API_IMAGE-registry/api:new}" ;;
  *start-backup-job*) echo job ;;
  *describe-backup-job*) echo FAILED ;;
esac
STUB
chmod +x "$work"/bin/*
run() { # run <db-admin image> [VAR=value]
  : >"$work/calls"
  env PATH="$work/bin:$PATH" CALLS="$work/calls" OSRA_ENV=production AWS_PROFILE=example DB_ADMIN_IMAGE="$1" "${@:2}" \
    bash "$work/up.sh" >"$work/out" 2>&1
}

# plans <what the env plan must carry beside its files>: nothing more, nothing less.
plans() {
  local got
  got=$(sed -n 's/.*env plan.*-var environment=production *\(.*\)-out=production.tfplan$/\1/p' "$work/calls" | xargs)
  [ "$got" = "$1" ] || fail "the env plan carries '$got', expected '$1'"
}
run - || fail "the plan step failed: $(cat "$work/out")"
plans "-target=aws_ecs_task_definition.api -target=aws_ecs_task_definition.db_admin"

# No service yet, read from a good state: everything but the service. An unreadable state: no plan at all.
run - STATE=aws_vpc.main || fail "an installation without a service was refused: $(cat "$work/out")"
plans "-var api_service_enabled=false"
missing="No state file was found!"
run - STATE="$missing" STATE_EXIT=1 OSRA_PROD_FIRST=yes || fail "the first installation was refused: $(cat "$work/out")"
plans "-var api_service_enabled=false"
unread() {
  if run - STATE_EXIT=1 "$@"; then fail "planned without a readable state: $*"; fi
  grep -q "state can't be read" "$work/out" || fail "stopped for another reason: $(cat "$work/out")"
  if grep -Eq 'env (plan|apply)' "$work/calls"; then fail "a plan or apply ran without a readable state"; fi
}
unread STATE=
unread STATE="$missing"
unread STATE="access denied" OSRA_PROD_FIRST=yes

apply() { touch "$work/env/production.tfplan"; echo schema >"$work/env/production.tfplan.phase"; run "$1" OSRA_PROD_APPLY=yes "${@:2}" && fail "the stand-in backup fails, so up.sh must too"; true; }
refused() { # refused <reason> <db-admin image> [VAR=value]
  apply "${@:2}"
  grep -q "$1" "$work/out" || fail "not refused with '$1': $(cat "$work/out")"
  if grep -q start-backup-job "$work/calls"; then fail "the backup started before the refusal"; fi
}
refused "have different images" registry/api:old
refused "can't be read" ""
refused "can't be read" None API_IMAGE=None
refused "can't be read" "" API_IMAGE=
refused "no db-admin task definition" registry/api:new NO_DB_ADMIN=yes
apply registry/api:new
grep -q start-backup-job "$work/calls" || fail "equal images were refused: $(cat "$work/out")"
# The database itself: a plan may change its settings, never its name, and never replace, delete or newly create it.
plan() { run - PLAN="$1"; }
main='  # aws_db_instance.main'
plan "$main will be updated in-place\n      ~ backup_retention_period = 0 -> 14\n        identifier = \"x-postgres-r1\"\n  # aws_x.y will be destroyed\n      ~ identifier = \"a\" -> \"b\"\n" ||
  fail "a change of the database's settings was refused: $(cat "$work/out")"
plan "$main will be created\n      + identifier = \"x-postgres\"\n" || fail "the first apply was refused: $(cat "$work/out")"
for bad in "$main will be updated in-place\n      ~ identifier = \"x-postgres\" -> \"x-postgres-r1\"\n" \
  "$main must be replaced\n" "$main will be destroyed\n" "$main will be created\n      + identifier = \"x-postgres-r1\"\n"; do
  if plan "$bad"; then fail "this plan was accepted: $bad"; fi
  grep -q "renames, replaces or deletes the database" "$work/out" || fail "refused for another reason: $(cat "$work/out")"
  [ ! -f "$work/env/production.tfplan" ] || fail "the refused plan is still there"
  touch "$work/env/production.tfplan"
  if run - PLAN="$bad" OSRA_PROD_APPLY=yes; then fail "this saved plan was applied: $bad"; fi
  if grep -q "env apply" "$work/calls"; then fail "the apply ran before the refusal"; fi
  rm -f "$work/env/production.tfplan"
done
echo "production upgrade: ok"
