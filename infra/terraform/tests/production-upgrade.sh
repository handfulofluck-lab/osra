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
  *"state list"*) echo aws_ecs_service.api ;;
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
  *"--task-definition task_definition_arn"*) echo registry/api:new ;;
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

run - || fail "the plan step failed: $(cat "$work/out")"
grep 'env plan' "$work/calls" | grep -- '-target=aws_ecs_task_definition.api ' | grep -q -- '-target=aws_ecs_task_definition.db_admin ' ||
  fail "the schema plan does not name both task definitions: $(grep plan "$work/calls")"

apply() { touch "$work/env/production.tfplan"; echo schema >"$work/env/production.tfplan.phase"; run "$1" OSRA_PROD_APPLY=yes && fail "the stand-in backup fails, so up.sh must too"; true; }
apply registry/api:old
grep -q "have different images" "$work/out" || fail "an old db-admin image was not refused: $(cat "$work/out")"
if grep -q start-backup-job "$work/calls"; then fail "the backup started before the refusal"; fi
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
