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
  *" show "*) printf '%s' "${PLAN-$(printf '{"resource_changes":[]}')}" ;;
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
change() { # change <actions> <name before> <name after> [address]
  local b=null a=null
  [ -z "$2" ] || b="{\"identifier\":\"$2\"}"
  [ -z "$3" ] || a="{\"identifier\":\"$3\"}"
  printf '{"resource_changes":[{"type":"aws_db_instance","address":"%s","change":{"actions":%s,"before":%s,"after":%s}},{"type":"aws_x","address":"aws_x.y","change":{"actions":["delete"],"before":{},"after":null}}]}' \
    "${4:-aws_db_instance.main}" "$1" "$b" "$a"
}
# Both ways: when planning, and with a plan that was saved before.
takes() { # takes <plan> [VAR=value]
  run - PLAN="$1" "${@:2}" || fail "this plan was refused: $1: $(cat "$work/out")"
  touch "$work/env/production.tfplan"; echo schema >"$work/env/production.tfplan.phase"
  run - PLAN="$1" OSRA_PROD_APPLY=yes "${@:2}" || true
  grep -q "env apply" "$work/calls" || fail "this saved plan was refused: $1: $(cat "$work/out")"
  rm -f "$work/env/production.tfplan"
}
refuses() { # refuses <reason> <plan> [VAR=value]
  if run - PLAN="$2" "${@:3}"; then fail "this plan was accepted: ${*:2}"; fi
  grep -q "$1" "$work/out" || fail "refused for another reason: ${*:2}: $(cat "$work/out")"
  [ ! -f "$work/env/production.tfplan" ] || fail "the refused plan is still there: ${*:2}: $(cat "$work/out")"
  touch "$work/env/production.tfplan"; echo schema >"$work/env/production.tfplan.phase"
  if run - PLAN="$2" OSRA_PROD_APPLY=yes "${@:3}"; then fail "this saved plan was applied: ${*:2}"; fi
  grep -q "$1" "$work/out" || fail "the saved plan was refused for another reason: ${*:2}: $(cat "$work/out")"
  if grep -q "env apply" "$work/calls"; then fail "the apply ran before the refusal"; fi
  rm -f "$work/env/production.tfplan"
}
sed -i 's/^\( *\*"state list"\)/  *"env plan -input"*) touch "$(dirname "$0")\/..\/env\/production.tfplan" ;;\n\1/' "$work/bin/terraform"
new=$(change '["create"]' "" x-postgres)
takes "$(change '["update"]' x-postgres-r1 x-postgres-r1)"
takes "$(change '["no-op"]' x-postgres x-postgres)"
takes "$new" OSRA_PROD_FIRST=yes STATE=aws_vpc.main
takes "$new" OSRA_PROD_FIRST=yes STATE="$missing" STATE_EXIT=1
breaks="renames, replaces, deletes or newly creates"
refuses "$breaks" "$(change '["update"]' x-postgres x-postgres-r1)"
refuses "$breaks" "$(change '["delete","create"]' x-postgres x-postgres)"
refuses "$breaks" "$(change '["create","delete"]' x-postgres x-postgres)"
refuses "$breaks" "$(change '["delete"]' x-postgres "")"
refuses "$breaks" "$(change '["forget"]' x-postgres "")"
refuses "$breaks" "$(change '["create"]' "" x-postgres-r1)" OSRA_PROD_FIRST=yes STATE=aws_vpc.main
# The first name again, but a service runs, the database is known, nobody said "first", or the state can't be read.
refuses "not a first installation" "$new"
refuses "not a first installation" "$new" OSRA_PROD_FIRST=yes
refuses "not a first installation" "$new" OSRA_PROD_FIRST=yes STATE=aws_db_instance.main
refuses "not a first installation" "$new" STATE=aws_vpc.main
refuses "state can't be read" "$new" OSRA_PROD_FIRST=yes STATE="access denied" STATE_EXIT=1
refuses "saved plan can't be read" ""
refuses "saved plan can't be read" '{"errored":true,"resource_changes":[]}'
refuses "saved plan can't be read" '{}'
echo "production upgrade: ok"
