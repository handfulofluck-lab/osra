# Runbook: RDS failover or reboot

**When to use it:** the alarm topic receives an `osra-<env>-rds-failover` event, or the
`alb-latency-p95`, `alb-traffic-drop` or `prisma-pool-timeouts` alarm fires.
**Owner:** production operations, which is Claude, with Kimi as the drilled fallback (AGENTS.md §6.6).
**Goal:** the API answers normally again within 5 minutes of the database coming back.

## Why this runbook exists

On 1 Dec 2026 the load test forced a Multi-AZ failover of the test database. The database was back
after 94 s. The API then answered every request in exactly 10 s, Prisma's pool timeout, for 21 minutes.
It recovered only when the service was redeployed. Nothing returned 5xx, so the error alarms stayed quiet.
The 29 Nov test showed the same thing.

Two changes make the API recover by itself:

- **A new connection pool (#1503, replaces #1327):** after a broken connection, or after at least 20 pool timeouts
  with no query completing for 10 s, a task opens a second pool, waits until that one reaches the database, and
  switches to it. #1327 closed the pool in use instead. When a socket to the old primary had gone silent, that call
  never returned and the task answered nothing any more until it was replaced.
- **The readiness check:** the target group checks `/health/ready` and replaces a task whose pool stays
  dead for 3 minutes.

Until both are live in an environment, step 3 below (force a new deployment) is **mandatory** after
every failover or reboot.

## Steps

1. **Confirm what happened.** Look at the RDS events for the instance, in the console or with
   `aws rds describe-events --source-identifier <db> --source-type db-instance --duration 60`. Note the
   failover start and end times, in UAE time.
2. **Check whether the API recovered.** It has recovered when all three of these are true:
   - ALB p95 (`TargetResponseTime` p95, 1-minute) is back under 1 s.
   - `RequestCount` is back to its usual level for the hour.
   - The API log shows no new `Timed out fetching a new connection` lines.

   With #1503 live, each affected task also logs `Prisma connection pool: replacement started` during the
   failover and `Prisma connection pool: replaced` a few seconds after the database is back. A task with the
   first line and not the second still can't reach the database. `replacement failed` with
   `failure: too_many_open_clients` means the task stopped trying: it already holds as many unanswered connections as
   it may. The readiness check then replaces it. The same happens when a second failover comes before the system has
   given up the dead sockets of the first, because a task never holds more than two pools.
3. **If the API has not recovered 3 minutes after the database is available, force a new deployment:**

   ```
   aws ecs update-service --cluster osra-<env>-api --service osra-<env>-api --force-new-deployment
   ```

   Wait for `aws ecs wait services-stable --cluster osra-<env>-api --services osra-<env>-api`, about
   5–8 minutes. Fresh tasks open fresh connections to the new primary.
4. **Verify again** with the checks in step 2. Also check that `/health/deep` answers `db: up`.
5. **Record it.** Post a comment on the team board (#1206) with:
   - the failover start and end times
   - how long the API was degraded, and whether step 3 was needed
   - the alarm that fired first

   If step 3 was needed in an environment where #1503 and the readiness check are live, that is a bug:
   open an issue.

## Drill

- Run the failover drill **every quarter in staging**, and before each major release. Use the load-test
  runner's `failover` step (PR #1346) or `aws rds reboot-db-instance --force-failover` during a steady load.
- Pass: the API recovers within **2 minutes** of the database coming back, with **no** forced deployment.
  The runner decides it: its `OUTCOME` line for the `failover` step says `ok` and gives the times
  (`loadtest/README.md`). A finished runner without that line, or `inconclusive`, is not a pass.
- Record each drill's result on the team board, with the date and the image sha.

## Related

- The alarms that point here: `infra/terraform/env/load_test_alarms.tf`.
- The readiness check: `services/api/src/routes/health.ts` (`/health/ready`) and the target group in
  `infra/terraform/env/ecs.tf`.
- Load-test lessons and data: the private security repo, issue #109.
