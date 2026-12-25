#!/bin/bash
# Load-test runner (loadtest/README.md, "Runner inside AWS"). It runs as an ECS task in the load-test stack, so the
# whole plan (seed, scenarios, soak) carries on when the operator's PC sleeps or drops off the network. The operator
# only starts it (`loadtest.sh start`) and reads the results (`loadtest.sh status` / `results`).
#
# Terraform (env/loadtest.tf) passes in, as container environment:
#   CLUSTER API_TASKDEF K6_TASKDEF SUBNETS API_SG K6_SG LOG_GROUP DEADLINE_UTC
#   ALB_SUFFIX TG_SUFFIX SERVICE RDS_ID API_URL
# `loadtest.sh start` adds RUN_ID, PLAN and K6_REF.
#
# PLAN is a space-separated list of steps, run in order:
#   indexes                         add the four hot-path indexes of migration 0050 (no-op once the image has them)
#   seed:FAMILIES                   synthetic families (scripts/loadtest-seed.ts, idempotent)
#   run:SCENARIO:FAMILIES:GENS[:K=V,K=V...]   k6 on GENS generator tasks; K=V go to k6 as -e
#   sleep:SECONDS                   pause (lets autoscaling settle between tiers)
#   failover                        force a Multi-AZ failover of the load-test database (chaos B) and measure when the
#                                   database and the API are back (see `failover_drill`); run it in the background of a
#                                   k6 step: `run:...:...:...:BG=1` starts the generators without waiting, the next
#                                   `failover` hits mid-load, and `wait` then collects the generators.
#   wait                            wait for the generators of the last background run and save their results
#   redeploy                        force a new deployment of the API service and wait until it is stable (clears a
#                                   connection pool a failover left dead, on images without #1327)
# A step that starts within 5 minutes of DEADLINE_UTC is skipped; a k6 run still going at the deadline is stopped.
# The deadline guard (guard.sh, a second ECS task in env/loadtest_runner.tf) scales everything to zero at the same time
# even if this task has died, so nothing keeps costing money while nobody is connected.
#
# Every step but `sleep` ends with one line `OUTCOME {json}`: "outcome" is ok, failed, refused, skipped, timed_out or
# inconclusive. The last line says what the whole plan came to, and so does the exit code: 0 passed, 1 not passed,
# 3 inconclusive (something that had to be seen was not seen). A finished runner alone proves nothing.
set -uo pipefail

for v in CLUSTER API_TASKDEF K6_TASKDEF SUBNETS API_SG K6_SG LOG_GROUP DEADLINE_UTC RUN_ID PLAN; do
  [ -n "${!v:-}" ] || { echo "runner: $v is not set" >&2; exit 2; }
done
DEADLINE_EPOCH=$(date -u -d "${DEADLINE_UTC}Z" +%s) || { echo "runner: bad DEADLINE_UTC '$DEADLINE_UTC'" >&2; exit 2; }
K6_REF=${K6_REF:-main}
TMP=${TMPDIR:-/tmp}
LOCAL_LOG=$TMP/progress.log
: >"$LOCAL_LOG"

now() { date -u +%s; }
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# Everything goes to this task's own log stream (prefix "runner") in the stack's log group: the organisation's SCP
# rules out an S3 bucket here, and `loadtest.sh results` copies the whole log group out before `down`.
log() { printf '%s %s\n' "$(stamp)" "$*" | tee -a "$LOCAL_LOG"; }
put() { # $1 = file, $2 = name: the file's lines, each prefixed so they can be grepped back out of the log stream
  sed "s|^|[$RUN_ID/$2] |" "$1" 2>/dev/null || true
}
PLAN_RESULT=passed
outcome() { # $1 = step label, $2 = kind, $3 = outcome, rest = key=value (a number, or a word without quotes in it)
  local line kv v
  line=$(printf '"run":"%s","step":"%s","kind":"%s","outcome":"%s"' "$RUN_ID" "$1" "$2" "$3")
  for kv in "${@:4}"; do
    v=${kv#*=}
    if [ -z "$v" ]; then v=null; elif ! [[ $v =~ ^-?[0-9]+$ ]]; then v="\"$v\""; fi
    line="$line,\"${kv%%=*}\":$v"
  done
  log "OUTCOME {$line}"
  case "$3" in
    ok) ;;
    inconclusive) [ "$PLAN_RESULT" = passed ] && PLAN_RESULT=inconclusive ;;
    *) PLAN_RESULT="not passed" ;;
  esac
  return 0
}
net() { printf 'awsvpcConfiguration={subnets=[%s],securityGroups=[%s],assignPublicIp=DISABLED}' "$SUBNETS" "$1"; }

# Wait for every task ARN in $@ to stop; stop them all if the deadline passes. Prints "id exitcode" lines.
wait_tasks() {
  local arns=("$@") left
  while :; do
    left=0
    for ((i = 0; i < ${#arns[@]}; i += 100)); do
      n=$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "${arns[@]:i:100}" \
        --query 'length(tasks[?lastStatus!=`STOPPED`])' --output text 2>/dev/null || echo 1)
      left=$((left + n))
    done
    [ "$left" -eq 0 ] && break
    if [ "$(now)" -ge "$DEADLINE_EPOCH" ]; then
      log "DEADLINE reached: stopping ${#arns[@]} task(s)"
      for a in "${arns[@]}"; do aws ecs stop-task --cluster "$CLUSTER" --task "$a" --reason "loadtest deadline" >/dev/null 2>&1 || true; done
      sleep 60
      break
    fi
    sleep 30
  done
  for ((i = 0; i < ${#arns[@]}; i += 100)); do
    aws ecs describe-tasks --cluster "$CLUSTER" --tasks "${arns[@]:i:100}" \
      --query 'tasks[].[taskArn, containers[0].exitCode, stoppedReason]' --output text
  done
}

# One-off command in the API image (same pattern as loadtest.sh run_api_task). $1 = name, $2 = shell, $3 = env JSON,
# $4 = text the command logs when its work is done. On 30 Nov both one-off steps finished their work and were then
# SIGKILLed on the way out (exit 137); with $4 set, a 137 counts as done when that text is in the task's log stream.
api_task() {
  local name=$1 cmd=$2 envjson=${3:-} done_text=${4:-} overrides arn out code
  overrides=$(printf '{"containerOverrides":[{"name":"api","command":["sh","-c",%s],"environment":[%s]}]}' \
    "$(printf '%s' "$cmd" | sed 's/\\/\\\\/g; s/"/\\"/g; s/^/"/; s/$/"/')" "$envjson")
  arn=$(aws ecs run-task --cluster "$CLUSTER" --task-definition "$API_TASKDEF" --launch-type FARGATE \
    --network-configuration "$(net "$API_SG")" --overrides "$overrides" --started-by "runner-$RUN_ID" \
    --query 'tasks[0].taskArn' --output text) || { log "FAIL $name: run-task refused"; return 1; }
  log "$name: task ${arn##*/}"
  out=$(wait_tasks "$arn"); code=$(printf '%s\n' "$out" | awk '{print $2}' | head -1)
  [ "$code" = 0 ] && { log "OK $name (log stream api/api/${arn##*/})"; return 0; }
  if [ "$code" = 137 ] && [ -n "$done_text" ] && aws logs filter-log-events --log-group-name "$LOG_GROUP" \
    --log-stream-names "api/api/${arn##*/}" --filter-pattern "\"$done_text\"" --query 'length(events)' --output text \
    2>/dev/null | grep -qv '^0$'; then
    log "OK $name: exit 137 after it logged '$done_text' (log stream api/api/${arn##*/})"; return 0
  fi
  log "FAIL $name: exit $code (log stream api/api/${arn##*/})"; return 1
}

retry3() { # run "$@" up to 3 times, 60 s apart; stop retrying near the deadline
  local i
  for i in 1 2 3; do
    "$@" && return 0
    [ "$i" -lt 3 ] && [ "$(now)" -lt $((DEADLINE_EPOCH - 600)) ] || break
    log "RETRY $2: try $((i + 1)) of 3 in 60 s"; sleep 60
  done
  return 1
}

# --- the failover drill -------------------------------------------------------------------------------------------
RECOVERY_GOAL_S=120 # docs/ops/runbook-rds-failover.md, "Drill": the API is back this soon after the database
STEADY_S=60         # answers without a miss for this long count as recovered; the load balancer goes round all tasks
DRILL_LIMIT_S=900   # stop watching after this
QUIET_S=180         # the database is back this long and the API never missed an answer: nothing was measured

utc() { [ -n "${1:-}" ] && date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }

# One request to /health/ready through the load balancer, as the families' traffic goes. Bash's own socket: the image
# is the AWS CLI and promises no HTTP client.
api_ready() {
  local hostport=${API_URL#http://}
  hostport=${hostport%%/*}
  # shellcheck disable=SC2016
  timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2" && printf "GET /health/ready HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n" "$1" >&3 &&
    IFS= read -r line <&3 && [[ $line == "HTTP/1."?" 200"* ]]' probe "${hostport%%:*}" "$([[ $hostport == *:* ]] && echo "${hostport##*:}" || echo 80)" 2>/dev/null
}

db_state() { # "status zone", empty when AWS does not answer. One short try: the watch on the API waits for it.
  AWS_MAX_ATTEMPTS=1 aws --cli-connect-timeout 3 --cli-read-timeout 5 rds describe-db-instances --db-instance-identifier "$RDS_ID" \
    --query 'DBInstances[0].[DBInstanceStatus,AvailabilityZone]' --output text 2>/dev/null | tr '\t' ' ' || true
}

# How the API came back, because "it is back" can also mean that ECS replaced the stuck tasks (3 Dec 2026).
drill_evidence() { # $1 = request epoch; sets UNHEALTHY and POOLS, empty when unknown
  local since_iso
  since_iso=$(utc "$1")
  UNHEALTHY=$(aws ecs describe-services --cluster "$CLUSTER" --services "${SERVICE:-}" \
    --query "length(services[0].events[?createdAt>='$since_iso' && contains(message,'unhealthy')])" --output text 2>/dev/null) || UNHEALTHY=""
  POOLS=$(aws logs filter-log-events --log-group-name "$LOG_GROUP" --log-stream-name-prefix api/ --start-time "$(($1 * 1000))" \
    --filter-pattern '"Prisma connection pool: replaced"' --query 'length(events)' --output text 2>/dev/null \
    | awk '/^[0-9]+$/ { n += $1 } END { if (NR) print n + 0 }') || POOLS=""
}

# Forces the failover and watches the database's status and the API once a second. All times are what this task saw,
# in UTC. `api_after_db_s` is the number the runbook's goal is about; it is 0 when the API was back first, which can
# happen because RDS reports `available` a little after the database takes connections again.
# A call can take seconds, so both ends are taken where they cannot shorten that number: an answer of the API counts
# from when it arrived, the database's return from when it was asked.
failover_drill() { # $1 = step label
  local label=$1 i t asked state status zone_before zone_after requested limit seen_away="" db_at="" degraded_at="" ok_since="" misses=0
  local next_db=0 recovered="" after_db="" verdict reason
  if [ -z "${API_URL:-}" ] || [ -z "${RDS_ID:-}" ]; then
    outcome "$label" failover inconclusive reason=not_configured; return
  fi
  for i in 1 2 3; do
    # Not ready before, or no way to see it: a failover now would cost an outage and measure nothing.
    api_ready || { log "FAILOVER not started: /health/ready does not answer 200"; outcome "$label" failover inconclusive reason=api_not_ready_before; return; }
    [ "$i" = 3 ] || sleep 1
  done
  read -r status zone_before <<<"$(db_state)"
  if [ "${status:-}" != available ]; then
    log "FAILOVER not started: the database is '${status:-unknown}'"; outcome "$label" failover inconclusive reason=database_not_available_before; return
  fi
  log "FAILOVER: forcing a Multi-AZ failover of $RDS_ID"
  requested=$(now)
  if ! aws rds reboot-db-instance --db-instance-identifier "$RDS_ID" --force-failover >/dev/null; then
    log "FAIL failover: reboot refused"; outcome "$label" failover refused requested_at="$(utc "$requested")"; return
  fi
  limit=$((requested + DRILL_LIMIT_S))
  [ "$limit" -le $((DEADLINE_EPOCH - 60)) ] || limit=$((DEADLINE_EPOCH - 60))
  while :; do
    [ "$(now)" -lt "$limit" ] || break
    if api_ready; then
      t=$(now)
      [ "$t" -lt "$limit" ] || break
      [ -n "$ok_since" ] || ok_since=$t
    else
      t=$(now)
      misses=$((misses + 1)); ok_since=""
      [ -n "$degraded_at" ] || { degraded_at=$t; log "FAILOVER: the API misses its first answer"; }
    fi
    if [ -z "$db_at" ] && [ "$t" -ge "$next_db" ]; then
      asked=$(now); next_db=$((asked + 3)); state=$(db_state); status=${state%% *}
      # RDS still says `available` for some seconds after the request: only a return counts.
      if [ -n "$status" ] && [ "$status" != available ]; then seen_away=1
      elif [ "$status" = available ] && [ -n "$seen_away" ]; then db_at=$asked; log "FAILOVER: $RDS_ID available again"; fi
    fi
    if [ -n "$db_at" ]; then
      if [ -n "$degraded_at" ] && [ -n "$ok_since" ] && [ $((t - ok_since)) -ge "$STEADY_S" ]; then recovered=$ok_since; break; fi
      [ -z "$degraded_at" ] && [ $((t - db_at)) -ge "$QUIET_S" ] && break
    fi
    sleep 1
  done
  read -r _ zone_after <<<"$(db_state)"
  if [ -n "$recovered" ]; then
    after_db=$((recovered > db_at ? recovered - db_at : 0))
    if [ "$after_db" -le "$RECOVERY_GOAL_S" ]; then verdict=ok reason=recovered; else verdict=failed reason=recovered_too_late; fi
  elif [ -z "$seen_away" ]; then verdict=inconclusive reason=database_never_seen_away
  elif [ -z "$db_at" ]; then verdict=timed_out reason=database_not_back
  elif [ -z "$degraded_at" ]; then verdict=inconclusive reason=api_never_seen_degraded
  else verdict=timed_out reason=api_not_back; fi
  drill_evidence "$requested"
  outcome "$label" failover "$verdict" reason="$reason" requested_at="$(utc "$requested")" db_available_at="$(utc "$db_at")" \
    api_degraded_at="$(utc "$degraded_at")" api_recovered_at="$(utc "$recovered")" api_after_db_s="$after_db" goal_s="$RECOVERY_GOAL_S" \
    api_misses="$misses" zone_before="${zone_before:-}" zone_after="${zone_after:-}" unhealthy_events="$UNHEALTHY" pools_replaced="$POOLS"
}

metrics() { # $1 = step label, $2 = start epoch. ALB p95 / 5xx, API and RDS CPU over the step, 1-minute points.
  local s e
  s=$(date -u -d "@$2" +%Y-%m-%dT%H:%M:%SZ); e=$(stamp)
  {
    echo "# $1  $s .. $e"
    [ -n "${ALB_SUFFIX:-}" ] && aws cloudwatch get-metric-statistics --namespace AWS/ApplicationELB --metric-name TargetResponseTime \
      --dimensions Name=LoadBalancer,Value="$ALB_SUFFIX" --start-time "$s" --end-time "$e" --period 60 --extended-statistics p95 p99 \
      --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,ExtendedStatistics.p95,ExtendedStatistics.p99]' --output text | sed 's/^/alb_latency_p95_p99 /'
    [ -n "${ALB_SUFFIX:-}" ] && for m in HTTPCode_Target_5XX_Count HTTPCode_ELB_5XX_Count RequestCount; do
      aws cloudwatch get-metric-statistics --namespace AWS/ApplicationELB --metric-name "$m" --dimensions Name=LoadBalancer,Value="$ALB_SUFFIX" \
        --start-time "$s" --end-time "$e" --period 60 --statistics Sum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Sum]' --output text | sed "s/^/$m /"
    done
    [ -n "${SERVICE:-}" ] && aws cloudwatch get-metric-statistics --namespace AWS/ECS --metric-name CPUUtilization \
      --dimensions Name=ClusterName,Value="$CLUSTER" Name=ServiceName,Value="$SERVICE" --start-time "$s" --end-time "$e" --period 60 \
      --statistics Average Maximum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Average,Maximum]' --output text | sed 's/^/api_cpu_avg_max /'
    [ -n "${SERVICE:-}" ] && aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" \
      --query 'services[0].[desiredCount,runningCount]' --output text | sed 's/^/api_tasks_desired_running /'
    [ -n "${RDS_ID:-}" ] && aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name CPUUtilization \
      --dimensions Name=DBInstanceIdentifier,Value="$RDS_ID" --start-time "$s" --end-time "$e" --period 60 \
      --statistics Average Maximum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Average,Maximum]' --output text | sed 's/^/rds_cpu_avg_max /'
    [ -n "${RDS_ID:-}" ] && aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name DatabaseConnections       --dimensions Name=DBInstanceIdentifier,Value="$RDS_ID" --start-time "$s" --end-time "$e" --period 60       --statistics Maximum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Maximum]' --output text | sed 's/^/rds_connections_max /'
    # Load test 1 Dec 2026: Redis and NAT were not recorded, so whether they were near a limit was a guess.
    [ -n "${REDIS_NODE:-}" ] && for m in EngineCPUUtilization DatabaseMemoryUsagePercentage CurrConnections; do
      aws cloudwatch get-metric-statistics --namespace AWS/ElastiCache --metric-name "$m" --dimensions Name=CacheClusterId,Value="$REDIS_NODE"         --start-time "$s" --end-time "$e" --period 60 --statistics Maximum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Maximum]' --output text | sed "s/^/redis_$m /"
    done
    [ -n "${NAT_ID:-}" ] && for nat in ${NAT_ID//,/ }; do
      for m in BytesOutToDestination PacketsDropCount ErrorPortAllocation; do
        aws cloudwatch get-metric-statistics --namespace AWS/NATGateway --metric-name "$m" --dimensions Name=NatGatewayId,Value="$nat"           --start-time "$s" --end-time "$e" --period 60 --statistics Sum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Sum]' --output text | sed "s/^/nat_$m /"
      done
    done
  } >"$TMP/metrics.txt" 2>&1
  put "$TMP/metrics.txt" "$1.metrics.txt"
}

k6_run() { # $1 = label, $2 = scenario, $3 = families, $4 = generators, $5 = K=V,K=V
  local label=$1 scenario=$2 families=$3 gens=$4 extra="" share script overrides arns=() batch out started
  share=$(awk -v n="$gens" 'BEGIN { printf "%.6f", 1 / n }')
  script="https://raw.githubusercontent.com/handfulofluck-lab/osra/$K6_REF/loadtest/k6/family-mix.js"
  IFS=, read -ra kvs <<<"${5:-}"
  for kv in ${kvs[@]+"${kvs[@]}"}; do [ -n "$kv" ] && extra="$extra,\"-e\",\"$kv\""; done
  overrides=$(printf '{"containerOverrides":[{"name":"k6","command":["run","--no-color","-e","SCENARIO=%s","-e","FAMILIES=%s","-e","SHARE=%s"%s,"%s"]}]}' \
    "$scenario" "$families" "$share" "$extra" "$script")
  started=$(now)
  log "START $label: $scenario, $families families, $gens generator(s) ${5:-}"
  local remaining=$gens
  while [ "$remaining" -gt 0 ]; do # run-task starts at most 10 tasks per call
    batch=$((remaining > 10 ? 10 : remaining))
    mapfile -t -O "${#arns[@]}" arns < <(aws ecs run-task --cluster "$CLUSTER" --task-definition "$K6_TASKDEF" --launch-type FARGATE \
      --count "$batch" --network-configuration "$(net "$K6_SG")" --overrides "$overrides" --started-by "runner-$RUN_ID" \
      --query 'tasks[].taskArn' --output text | tr '\t' '\n' | sed '/^$/d')
    remaining=$((remaining - batch))
  done
  if [ "${#arns[@]}" -lt "$gens" ]; then
    log "WARN $label: only ${#arns[@]} of $gens generators started (quota?)"
    [ "${#arns[@]}" -eq 0 ] && { log "FAIL $label: no generator started"; outcome "$label" run refused generators=0 wanted="$gens"; return 1; }
  fi
  if [[ ",${5:-}," == *",BG=1,"* ]]; then
    BG_LABEL=$label; BG_STARTED=$started; BG_GENS=$gens; BG_ARNS=("${arns[@]}")
    log "BACKGROUND $label: ${#arns[@]} generator(s) running; a later 'wait' step collects them"
    return 0
  fi
  k6_collect "$label" "$started" "$gens" "${arns[@]}"
}

k6_collect() { # $1 = label, $2 = start epoch, $3 = generators asked for, rest = task ARNs
  local label=$1 started=$2 gens=$3 out crossed other
  shift 3
  local arns=("$@")
  out=$(wait_tasks "${arns[@]}")
  printf '%s\n' "$out" >"$TMP/$label.exit"
  put "$TMP/$label.exit" "$label.exitcodes.txt"
  # The k6 summaries stay in their own streams (k6/k6/<task id>); `loadtest.sh results` copies them out.
  log "$label generators: $(for a in "${arns[@]}"; do printf '%s ' "${a##*/}"; done)"
  metrics "$label" "$started"
  # k6 exits 99 when a threshold fails: that is a result, not a runner error.
  log "END $label: exit codes $(printf '%s\n' "$out" | awk '{print $2}' | sort | uniq -c | tr -s ' \n' ' ')"
  crossed=$(awk '$2 == 99 { n++ } END { print n + 0 }' "$TMP/$label.exit")
  other=$(awk '$2 != 0 && $2 != 99 { n++ } END { print n + 0 }' "$TMP/$label.exit")
  outcome "$label" run "$([ "$other" -eq 0 ] && [ "${#arns[@]}" -eq "$gens" ] && echo ok || echo failed)" \
    generators="${#arns[@]}" wanted="$gens" thresholds_crossed="$crossed" ended_early="$other"
}

# Four indexes from migration 0050_hot_path_indexes (#1324), through the API image's Prisma client. CONCURRENTLY so
# a re-run on a busy table does not block; IF NOT EXISTS so it is a no-op once the image carries the migration.
INDEX_JS='const {PrismaClient}=require("@prisma/client");const p=new PrismaClient();(async()=>{for(const [t,c] of [["Geofence","childId"],["Device","childId"],["Child","familyId"],["Parent","familyId"]]){const n=t+"_"+c+"_idx";await p.$executeRawUnsafe(`CREATE INDEX CONCURRENTLY IF NOT EXISTS "${n}" ON "${t}"("${c}")`);await p.$executeRawUnsafe(`ANALYZE "${t}"`);console.log("index ok",n)}const r=await p.$queryRawUnsafe(`SELECT indexname FROM pg_indexes WHERE indexname LIKE ANY (ARRAY[$$Geofence_childId%$$,$$Device_childId%$$,$$Child_familyId%$$,$$Parent_familyId%$$])`);console.log(JSON.stringify(r));await p.$disconnect()})().catch(e=>{console.error(e);process.exit(1)})'

log "runner $RUN_ID: plan [$PLAN], k6 scripts at $K6_REF, deadline $(date -u -d "@$DEADLINE_EPOCH" +%Y-%m-%dT%H:%M:%SZ)"
step=0
BG_ARNS=(); BG_LABEL=""; BG_STARTED=0; BG_GENS=0
for s in $PLAN; do
  step=$((step + 1))
  label=$(printf '%02d-%s' "$step" "$(printf '%s' "$s" | cut -d: -f1-3 | tr ':' '-')")
  if [ "$(now)" -ge $((DEADLINE_EPOCH - 300)) ]; then log "SKIP $label: less than 5 min to the deadline"; outcome "$label" "${s%%:*}" skipped reason=deadline; continue; fi
  IFS=: read -r kind a b c d <<<"$s"
  case "$kind" in
    # One-off steps retry by themselves (3 tries), so an approved plan never stops for a transient failure and never
    # needs a new launch (and a new approval) from the operator's machine.
    indexes) retry3 api_task "$label" "node -e '$INDEX_JS'" "" "Parent_familyId_idx" \
      && outcome "$label" indexes ok || outcome "$label" indexes failed ;;
    seed) retry3 api_task "$label" "node_modules/.bin/tsx scripts/loadtest-seed.ts" \
      "{\"name\":\"LOADTEST_SEED_CONFIRM\",\"value\":\"synthetic-only\"},{\"name\":\"LOADTEST_FAMILIES\",\"value\":\"$a\"},{\"name\":\"LOADTEST_HISTORY_DAYS\",\"value\":\"1\"}" "[loadtest-seed] done" \
      && outcome "$label" seed ok \
      || { log "STOP: seeding failed, the scenarios would measure an empty database"; outcome "$label" seed failed; break; } ;;
    run) k6_run "$label" "$a" "$b" "${c:-1}" "${d:-}" ;;
    sleep) log "sleep $a s"; sleep "$a" ;;
    failover) failover_drill "$label" ;;
    redeploy)
      log "REDEPLOY: forcing a new deployment of $SERVICE"
      if aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --force-new-deployment >/dev/null; then
        aws ecs wait services-stable --cluster "$CLUSTER" --services "$SERVICE" && outcome "$label" redeploy ok \
          || { log "WARN redeploy: not stable after the waiter's 10 min"; outcome "$label" redeploy timed_out; }
      else
        log "FAIL redeploy: update-service refused"; outcome "$label" redeploy refused
      fi ;;
    wait)
      if [ "${#BG_ARNS[@]}" -gt 0 ]; then k6_collect "$BG_LABEL" "$BG_STARTED" "$BG_GENS" "${BG_ARNS[@]}"; BG_ARNS=()
      else log "SKIP $label: no background run to wait for"; outcome "$label" wait skipped reason=no_background_run; fi ;;
    *) log "SKIP $label: unknown step '$s'"; outcome "$label" unknown skipped reason=unknown_step ;;
  esac
done
[ "${#BG_ARNS[@]}" -gt 0 ] && k6_collect "$BG_LABEL" "$BG_STARTED" "$BG_GENS" "${BG_ARNS[@]}"
log "DONE runner $RUN_ID: $PLAN_RESULT"
case "$PLAN_RESULT" in passed) exit 0 ;; inconclusive) exit 3 ;; *) exit 1 ;; esac
