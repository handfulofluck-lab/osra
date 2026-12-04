#!/bin/bash
# Deadline guard (loadtest/README.md, "Runner inside AWS"). A small ECS task, started next to the runner by
# `loadtest.sh start`, that sleeps until DEADLINE_UTC and then makes the stack cost (almost) nothing, whether or not
# anyone is connected and even if the runner has died:
#   - pins the API's autoscaling range at 0 and sets its desired count to 0;
#   - stops every other task in the cluster (runner, k6 generators, one-off API tasks);
#   - stops the database.
# NAT, ALB, Valkey and storage stay until `loadtest.sh down` (cents per hour).
# It is an ECS task rather than an EventBridge schedule because this account's guard policies only let load-test
# roles be passed to ECS tasks, and the organisation's SCP denies EventBridge Scheduler.
#
# Terraform (env/loadtest_runner.tf) passes: CLUSTER SERVICE RDS_ID DEADLINE_UTC.
set -uo pipefail
for v in CLUSTER SERVICE RDS_ID DEADLINE_UTC; do
  [ -n "${!v:-}" ] || { echo "guard: $v is not set" >&2; exit 2; }
done
deadline=$(date -u -d "${DEADLINE_UTC}Z" +%s) || { echo "guard: bad DEADLINE_UTC '$DEADLINE_UTC'" >&2; exit 2; }
echo "$(date -u +%FT%TZ) guard armed for $DEADLINE_UTC UTC"

while [ "$(date -u +%s)" -lt "$deadline" ]; do
  left=$((deadline - $(date -u +%s)))
  sleep $((left > 300 ? 300 : left))
done

echo "$(date -u +%FT%TZ) DEADLINE: scaling the load-test stack to zero"
aws application-autoscaling register-scalable-target --service-namespace ecs --scalable-dimension ecs:service:DesiredCount \
  --resource-id "service/$CLUSTER/$SERVICE" --min-capacity 0 --max-capacity 0 \
  && echo "autoscaling pinned at 0" || echo "WARN autoscaling: call refused"
aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --desired-count 0 >/dev/null \
  && echo "API desired count 0" || echo "WARN update-service refused"
# Every running task except guards (this one included), found by task-definition family.
for t in $(aws ecs list-tasks --cluster "$CLUSTER" --desired-status RUNNING --query 'taskArns[]' --output text); do
  family=$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$t" --query 'tasks[0].taskDefinitionArn' --output text)
  case "$family" in *-guard:*) continue ;; esac
  aws ecs stop-task --cluster "$CLUSTER" --task "$t" --reason "loadtest deadline guard" >/dev/null && echo "stopped ${t##*/}"
done
for i in 1 2 3 4 5 6; do # the database refuses to stop while it is modifying or failing over: retry for 30 min
  if aws rds stop-db-instance --db-instance-identifier "$RDS_ID" >/dev/null 2>&1; then echo "database $RDS_ID stopping"; break; fi
  state=$(aws rds describe-db-instances --db-instance-identifier "$RDS_ID" --query 'DBInstances[0].DBInstanceStatus' --output text 2>/dev/null)
  [ "$state" = stopped ] || [ "$state" = stopping ] && { echo "database already $state"; break; }
  echo "database is $state; retry $i in 5 min"; sleep 300
done
echo "$(date -u +%FT%TZ) guard done"
