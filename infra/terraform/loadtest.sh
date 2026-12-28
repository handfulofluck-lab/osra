#!/usr/bin/env bash
# The throw-away load-test stack (loadtest/README.md). Staging AWS account, eu-north-1, its own base and env state.
# Never staging's stack, never production.
#
#   ./infra/terraform/loadtest.sh up   -auto-approve        # base + env, migrate, start the API (prints the URL)
#   ./infra/terraform/loadtest.sh seed 10000                # synthetic families (idempotent; can be re-run)
#   ./infra/terraform/loadtest.sh run  steady 10000 3 <ref> # SCENARIO FAMILIES GENERATORS [git ref of the k6 scripts]
#   ./infra/terraform/loadtest.sh start "<plan>" [<ref>]    # the whole plan, run INSIDE AWS by the runner task
#   ./infra/terraform/loadtest.sh status [TASK_ID]          # the runner's progress, from its log stream
#   ./infra/terraform/loadtest.sh results [DIR]             # copy runner, guard, k6 and seed logs to DIR (down does this too)
#   ./infra/terraform/loadtest.sh down -auto-approve        # results copied out, env, then the load-test base: nothing is left
#
# `start` needs loadtest_deadline_utc in env/loadtest.tfvars: it starts the deadline guard task first, which at that time
# scales the API to zero, stops every other task and stops the database, whether or not anyone is connected
# (env/loadtest_runner.tf). Plan steps:
# loadtest/runner/run-plan.sh. Example (day 2 rerun):
#   start "indexes seed:50000 run:smoke:1000:1 run:steady:50000:12:DURATION=20m run:steady:50000:12:HEADROOM=3,DURATION=10m run:steady:10000:3:DURATION=120m"
#
# Run it from a SEPARATE worktree that has only base/loadtest.tfvars and env/loadtest.tfvars: Terraform auto-loads
# terraform.tfvars, so a staging file next to them would quietly fill values (same rule as production).
set -euo pipefail

# With MSYS_NO_PATHCONV=1 (below) Git Bash no longer turns /c/... into C:/... for terraform.exe, so take the
# Windows form from pwd -W where it exists (Git Bash); elsewhere pwd -W fails and plain pwd is used.
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && { pwd -W 2>/dev/null || pwd; })
STAGING_ACCOUNT=222207908538
: "${AWS_PROFILE:=osra-staging}"
: "${AWS_REGION:=eu-north-1}"
export AWS_PROFILE AWS_REGION
# Git Bash on Windows rewrites arguments that look like paths ("/ecs/osra-loadtest-api" became a Windows path on
# 1 Dec and every log call failed); keep AWS names as they are.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

cmd=${1:-}
[ -n "$cmd" ] || { sed -n '2,20p' "$0"; exit 1; }
shift

command -v terraform >/dev/null 2>&1 || { echo "terraform is not on PATH" >&2; exit 1; }
command -v aws >/dev/null 2>&1 || { echo "aws CLI is not on PATH" >&2; exit 1; }

# Saturday 28 Nov 2026 family test on staging ends ~17:30 UAE (13:30 UTC): nothing before it (Karim's rule).
# Compared as YYYYMMDDHHMM digits, because macOS/BSD `date` has no GNU `-d` (Codex's review of #1281). `down` is
# never blocked by the clock: tearing down must always be possible.
NOT_BEFORE_UTC=202611281330
if [ "$cmd" != down ] && [ "$(date -u +%Y%m%d%H%M)" -lt "$NOT_BEFORE_UTC" ]; then
  echo "refusing: no load-test stack before the Saturday family test ends (Sat 28 Nov 17:30 UAE)." >&2
  exit 1
fi

account=$(aws sts get-caller-identity --query Account --output text)
[ "$account" = "$STAGING_ACCOUNT" ] || { echo "refusing: credentials are for account $account, not the staging account." >&2; exit 1; }

for stack in base env; do
  if [ -f "$HERE/$stack/terraform.tfvars" ]; then
    echo "refusing: $stack/terraform.tfvars (staging) is present and would be auto-loaded. Use a separate worktree." >&2
    exit 1
  fi
  [ -f "$HERE/$stack/loadtest.tfvars" ] || { echo "missing $stack/loadtest.tfvars (copy the .example)" >&2; exit 1; }
  grep -q '^environment *= *"loadtest"' "$HERE/$stack/loadtest.tfvars" || { echo "refusing: $stack/loadtest.tfvars must say environment = \"loadtest\"." >&2; exit 1; }
done
# The env must read the load-test base, never staging's (Terraform's loadtest_guard refuses it too).
grep -q '^base_state_key *= *"loadtest/base/terraform.tfstate"' "$HERE/env/loadtest.tfvars" \
  || { echo "refusing: env/loadtest.tfvars must say base_state_key = \"loadtest/base/terraform.tfstate\"." >&2; exit 1; }

init_stack() { terraform -chdir="$HERE/$1" init -input=false -reconfigure -backend-config="$HERE/backend/loadtest-$1.hcl" >/dev/null; }
out() { terraform -chdir="$HERE/env" output -raw "$1"; }

run_api_task() { # $1 = shell command inside the API image, $2 = extra env JSON entries
  cluster=$(out cluster_name); taskdef=$(out task_definition_arn)
  subnets=$(out private_subnet_ids); sg=$(out api_security_group_id)
  overrides=$(printf '{"containerOverrides":[{"name":"api","command":["sh","-c","%s"],"environment":[%s]}]}' "$1" "$2")
  arn=$(aws ecs run-task --cluster "$cluster" --task-definition "$taskdef" --launch-type FARGATE \
    --network-configuration "awsvpcConfiguration={subnets=[$subnets],securityGroups=[$sg],assignPublicIp=DISABLED}" \
    --overrides "$overrides" --query 'tasks[0].taskArn' --output text)
  echo "    task $arn"
  aws ecs wait tasks-stopped --cluster "$cluster" --tasks "$arn"
  code=$(aws ecs describe-tasks --cluster "$cluster" --tasks "$arn" --query 'tasks[0].containers[?name==`api`].exitCode | [0]' --output text)
  [ "$code" = 0 ] || { echo "task exited $code; logs: $(out log_group_name), stream prefix api" >&2; exit 1; }
}

copy_results() { # $1 = directory: every runner, guard, k6 and one-off API stream of the stack's log group, one file each
  local dir=$1 group prefix streams stream n=0
  group=$(out log_group_name); mkdir -p "$dir"
  for prefix in runner guard k6 api/api; do
    # A failed listing must fail the copy (on 1 Dec it failed silently and `down` then deleted the only copy).
    streams=$(aws logs describe-log-streams --log-group-name "$group" --log-stream-name-prefix "$prefix/" \
      --query 'logStreams[].logStreamName' --output text) || { echo "copy_results: cannot list $prefix/ streams" >&2; return 1; }
    for stream in $streams; do
      [ "$stream" = None ] && continue
      aws logs filter-log-events --log-group-name "$group" --log-stream-names "$stream" --query 'events[].message' \
        --output text | tr '\t' '\n' >"$dir/$(printf '%s' "$stream" | tr '/' '_').log" || return 1
      n=$((n + 1))
    done
  done
  [ "$n" -gt 0 ] || { echo "copy_results: no log streams copied from $group" >&2; return 1; }
  echo "Results in $dir ($n streams)"
}

stop_all_tasks() { # every task in the load-test cluster, then wait: ECS refuses to delete a cluster with tasks
  local cluster service arns
  cluster=$(out cluster_name 2>/dev/null) || return 0
  service=$(out service_name 2>/dev/null) || service=""
  [ -n "$service" ] && { aws ecs update-service --cluster "$cluster" --service "$service" --desired-count 0 >/dev/null 2>&1 || true; }
  arns=$(aws ecs list-tasks --cluster "$cluster" --query 'taskArns' --output text 2>/dev/null) || return 0
  if [ -z "$arns" ] || [ "$arns" = None ]; then return 0; fi
  for a in $arns; do aws ecs stop-task --cluster "$cluster" --task "$a" --reason "loadtest down" >/dev/null || true; done
  aws ecs wait tasks-stopped --cluster "$cluster" --tasks $arns || aws ecs wait tasks-stopped --cluster "$cluster" --tasks $arns || true
}

case "$cmd" in
  up)
    printf '%s\n' "$(date -u +%s)" >"$HERE/.loadtest-start"
    echo "==> load-test base"
    init_stack base
    terraform -chdir="$HERE/base" apply -input=false -var-file=loadtest.tfvars "$@"
    echo "==> load-test env (no API service yet)"
    init_stack env
    terraform -chdir="$HERE/env" apply -input=false -var-file=loadtest.tfvars -var api_service_enabled=false "$@"
    echo "==> migrate"
    run_api_task "node_modules/.bin/prisma migrate deploy" ""
    echo "==> load-test env (API service)"
    terraform -chdir="$HERE/env" apply -input=false -var-file=loadtest.tfvars "$@"
    echo "Load-test API: $(out api_url)"
    ;;
  seed)
    families=${1:?seed FAMILIES}
    echo "==> seed $families synthetic families"
    init_stack env
    run_api_task "node_modules/.bin/tsx scripts/loadtest-seed.ts" \
      "{\"name\":\"LOADTEST_SEED_CONFIRM\",\"value\":\"synthetic-only\"},{\"name\":\"LOADTEST_FAMILIES\",\"value\":\"$families\"},{\"name\":\"LOADTEST_HISTORY_DAYS\",\"value\":\"${LOADTEST_HISTORY_DAYS:-1}\"}"
    ;;
  run)
    scenario=${1:?run SCENARIO FAMILIES GENERATORS [REF]}; families=${2:?FAMILIES}; generators=${3:-1}; ref=${4:-main}
    init_stack env
    cluster=$(out cluster_name); taskdef=$(out loadtest_k6_task_definition_arn)
    subnets=$(out private_subnet_ids); sg=$(out loadtest_k6_security_group_id)
    [ -n "$taskdef" ] || { echo "no k6 task definition: is loadtest_mode = true in env/loadtest.tfvars?" >&2; exit 1; }
    share=$(awk -v n="$generators" 'BEGIN { printf "%.6f", 1 / n }')
    script="https://raw.githubusercontent.com/handfulofluck-lab/osra/$ref/loadtest/k6/family-mix.js"
    extra=""
    for kv in ${K6_EXTRA:-}; do extra="$extra,\"-e\",\"$kv\""; done
    overrides=$(printf '{"containerOverrides":[{"name":"k6","command":["run","--no-color","-e","SCENARIO=%s","-e","FAMILIES=%s","-e","SHARE=%s"%s,"%s"]}]}' "$scenario" "$families" "$share" "$extra" "$script")
    echo "==> $scenario, $families families, $generators generator(s), scripts at $ref"
    aws ecs run-task --cluster "$cluster" --task-definition "$taskdef" --launch-type FARGATE --count "$generators" \
      --network-configuration "awsvpcConfiguration={subnets=[$subnets],securityGroups=[$sg],assignPublicIp=DISABLED}" \
      --overrides "$overrides" --query 'tasks[].taskArn' --output text
    echo "Results: CloudWatch log group $(out log_group_name), stream prefix k6 (one stream per generator)."
    ;;
  start)
    plan=${1:?start "PLAN" [REF]}; ref=${2:-main}
    init_stack env
    taskdef=$(out loadtest_runner_task_definition_arn); guard=$(out loadtest_guard_task_definition_arn); deadline=$(out loadtest_deadline_utc)
    [ -n "$taskdef" ] || { echo "no runner task definition: is loadtest_mode = true?" >&2; exit 1; }
    [ -n "$deadline" ] || { echo "refusing: set loadtest_deadline_utc in env/loadtest.tfvars and apply, then start." >&2; exit 1; }
    [ "$(date -u +%Y-%m-%dT%H:%M:%S)" \< "$deadline" ] || { echo "refusing: the deadline $deadline UTC has passed." >&2; exit 1; }
    run_id=$(date -u +%Y%m%dT%H%MZ)
    cluster=$(out cluster_name); subnets=$(out private_subnet_ids); sg=$(out loadtest_k6_security_group_id)
    netcfg="awsvpcConfiguration={subnets=[$subnets],securityGroups=[$sg],assignPublicIp=DISABLED}"
    # The guard first: if anything after this fails, the stack still goes to zero at the deadline.
    garn=$(aws ecs run-task --cluster "$cluster" --task-definition "$guard" --launch-type FARGATE --network-configuration "$netcfg" \
      --started-by "guard-$run_id" --query 'tasks[0].taskArn' --output text)
    [ -n "$garn" ] && [ "$garn" != None ] || { echo "refusing to start the runner: the deadline guard did not start." >&2; exit 1; }
    overrides=$(printf '{"containerOverrides":[{"name":"runner","environment":[{"name":"RUN_ID","value":"%s"},{"name":"PLAN","value":"%s"},{"name":"K6_REF","value":"%s"}]}]}' "$run_id" "$plan" "$ref")
    arn=$(aws ecs run-task --cluster "$cluster" --task-definition "$taskdef" --launch-type FARGATE --network-configuration "$netcfg" \
      --overrides "$overrides" --started-by "runner-$run_id" --query 'tasks[0].taskArn' --output text)
    printf '%s\n' "${arn##*/}" >"$HERE/.loadtest-run"
    echo "Guard ${garn##*/} armed for $deadline UTC. Runner $run_id started (${arn##*/}). Follow it with: loadtest.sh status"
    ;;
  status)
    init_stack env
    task=${1:-$(cat "$HERE/.loadtest-run" 2>/dev/null || true)}
    [ -n "$task" ] || { echo "no runner task id: pass one, or start a run first" >&2; exit 1; }
    aws logs filter-log-events --log-group-name "$(out log_group_name)" --log-stream-names "runner/runner/$task" \
      --query 'events[].message' --output text | tr '\t' '\n' | grep -v '^\[' | tail -n "${LINES_SHOWN:-25}"
    ;;
  results)
    init_stack env
    copy_results "${1:-$HERE/../../loadtest-results/$(date -u +%Y%m%dT%H%MZ)}"
    ;;
  down)
    echo "==> load-test results copied out of the log group before it goes"
    init_stack env
    if [ -z "${LOADTEST_SKIP_RESULTS:-}" ] && group=$(out log_group_name 2>/dev/null) && [ -n "$group" ] \
      && aws logs describe-log-groups --log-group-name-prefix "$group" --query 'logGroups[0].logGroupName' --output text 2>/dev/null | grep -q .; then
      copy_results "${LOADTEST_RESULTS_DIR:-$HERE/../../loadtest-results/$(date -u +%Y%m%dT%H%MZ)}" \
        || { echo "refusing: could not copy the results out (retry, or LOADTEST_SKIP_RESULTS=1 to tear down without them)." >&2; exit 1; }
    fi
    echo "==> stopping every task in the cluster first (1 Dec 2026: destroy failed three times while tasks drained)"
    stop_all_tasks
    echo "==> load-test env destroy"
    terraform -chdir="$HERE/env" destroy -input=false -var-file=loadtest.tfvars "$@"
    echo "==> load-test base destroy (throw-away; staging's base is a different state and is not touched)"
    init_stack base
    terraform -chdir="$HERE/base" destroy -input=false -var-file=loadtest.tfvars "$@"
    if [ -s "$HERE/.loadtest-start" ]; then
      start=$(cat "$HERE/.loadtest-start"); hours=$(awk -v s="$(( $(date -u +%s) - start ))" 'BEGIN { printf "%.2f", s / 3600 }')
      echo "Load-test stack lived ${hours} h. Check the real spend in Cost Explorer (tag Environment=loadtest) the next day."
      rm -f "$HERE/.loadtest-start"
    fi
    ;;
  *) echo "unknown command '$cmd' (up | seed | run | start | status | results | down)" >&2; exit 1 ;;
esac
