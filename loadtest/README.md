# Load test: simulated families against a throw-away copy of the backend

Plan, targets and cost: the load-test plan of 27 Nov 2026 (project files, `testing/load-test/`). Karim approved
**Sunday 29 Nov only, cap US$50**: tiers T1 (1,000 families) and T2 (10,000 families) and the T2 scenarios.

**Never point this at staging or production.** `family-mix.js` refuses any `*.osratech.com` address, and
`infra/terraform/loadtest.sh` refuses before Sat 28 Nov 17:30 UAE, refuses any account but staging, and refuses to run
next to a staging `terraform.tfvars`.

## What is where

| Path | What |
|---|---|
| `infra/terraform/loadtest.sh` | `up` / `seed N` / `run SCENARIO FAMILIES GENERATORS [REF]` / `down` for the load-test stack |
| `infra/terraform/env/loadtest.tf` | Everything gated on `loadtest_mode`: API scope + raised per-address limit + AI stub sidecar + warn logs, the k6 task, the NAT-only ALB rule. Production's guard refuses it |
| `infra/terraform/{base,env}/loadtest.tfvars.example`, `backend/loadtest-*.hcl` | Own base and env, own state keys (`loadtest/...`), staging account, production-like sizes |
| `services/api/scripts/loadtest-seed.ts` | Writes N synthetic families straight into Postgres (refuses outside the load-test stack) |
| `services/api/src/lib/rateLimits.ts` | `RATE_LIMIT_GLOBAL_MAX`, honoured only with `OSRA_DEPLOYMENT_SCOPE=loadtest` |
| `loadtest/ai-stub/server.mjs` | `/analyze` stand-in: fixed safe verdict after 300 ms, no model, no spend |
| `loadtest/k6/family-mix.js` | Scenarios: `smoke`, `steady`, `push_outage`, `storm`, `parent_rush`, `signup`, `sockets`, `same_phone`, `waiting` |
| `loadtest/k6/lib/` | `ids.js` (the id rule shared with the seed), `calls.js` (the request mix), `auth.js` (tokens and device signatures minted in k6) |
| `loadtest/smoke/` | Node versions of one pass of the mix and of the parent-rush WebSocket check, to try everything locally first |

## Synthetic families

Family `i` has ids `0000000K-1000-4000-8000-<hex12(i*16+sub)>` (K = 1 family, 2 parent, 3 child, 4 device). Even
families have 2 parents and 3 devices, odd ones 1 parent and 2 devices (1.5 and 2.5 on average). Device tokens and parent
tokens are minted from the load-test stack's own `JWT_SECRET` with the API's claims; device HMAC secrets are
`HMAC(JWT_SECRET, "lt-device:" + deviceId)`. No credentials file exists. Names are `LT Family 000042`, e-mails end in
`.invalid`, there are no push tokens, and nothing is real.

## Runner inside AWS (no operator PC needed)

Added 30 Nov 2026 after day 2 died at the seed step on an STS timeout from the operator PC's network. The plan runs as
one ECS task in the load-test stack (`loadtest/runner/run-plan.sh`), next to a deadline-guard task
(`loadtest/runner/guard.sh`), both wired in `infra/terraform/env/loadtest_runner.tf`:

1. Put `loadtest_deadline_utc` (UTC) in `env/loadtest.tfvars`, then `loadtest.sh up -auto-approve` (re-run it if the PC
   drops: Terraform picks up where it stopped).
2. `loadtest.sh start "<plan>"` starts the guard, then the runner, and returns. From here nothing depends on the PC:
   the runner starts the seed task and the k6 generators, waits for them, and logs progress, exit codes and per-step
   CloudWatch numbers (ALB p95/p99 and 5xx, API and RDS CPU, task counts) to its log stream.
3. `loadtest.sh status` shows the runner's progress from any machine with the profile; `loadtest.sh results DIR`
   copies every runner, guard, k6 and seed log stream out of the log group.
4. At `loadtest_deadline_utc` the guard pins the API's autoscaling at 0, sets its desired count to 0, stops every other
   task and stops the database, whether or not anyone is connected and even if the runner has died. The runner itself
   skips steps within 5 minutes of the deadline and stops k6 tasks still running at it.
5. `loadtest.sh down -auto-approve` copies the logs to `loadtest-results/` first, then destroys everything.

Both are ECS tasks because the account's guard policy lets `osra-loadtest-*` roles be passed to ECS tasks only, and
the organisation's SCP denies EventBridge Scheduler and S3 bucket creation to the deployer (checked 1 Dec 2026).

Plan steps: `indexes`, `seed:N`, `run:SCENARIO:FAMILIES:GENERATORS[:K=V,K=V]` (K=V become k6 `-e`; `BG=1` leaves it
running), `sleep:SECONDS`, `failover` (forced Multi-AZ DB failover, chaos B), `wait` (collect the background run),
`redeploy` (force a new API deployment and wait). Failover drill: `run:steady:10000:3:DURATION=30m,BG=1 sleep:600 failover wait`
(the first five minutes are the ramp-up; no `redeploy`, because the API must come back by itself).

One phone against everybody (Ahmed, osra#2321): `run:same_phone:10000:3:DURATION=5m`, before the failover drill. The
steady mix runs, and about every 10 seconds one phone sends the same upload 30 times at once. Passed means
`outcome` `ok` **and** `thresholds_crossed` 0 in this step's `OUTCOME` line: every other phone and parent got a 2xx, and
the phone itself only 2xx or 503 (try again). When a threshold is crossed, k6's last line names it: `dropped_iterations`
or `same_upload_answers{kind:stored,...}` means the test was incomplete (too few generators, or a server too slow to take
it all), any other one that it failed. Response times don't count here, they are in the summary as numbers. The drill then follows after `sleep:120`.

Computers that wait for a command (#2354): `run:waiting:1000:3:WAITERS=4000,WAIT_FAMILIES=20000,DURATION=8m`. It needs
20,000 seeded families and an API with `api_command_wait_max_open` set. 1,000 families use the app; the third device of the
even families above them is a computer that waits. The summary has the times of `sos`, `lock_computer` and `sign_in`,
`lock_to_computer_ms` (from the Lock's row in the database to the computer, for Locks sent to a computer that asks) and
`wait_answers` by kind. How many really waited, on average: `wait_answers` a second times the average seconds of
`computer_question`. Compare with the same line plus `WAIT_WORD=0`: the computers then ask once a minute. A task
replaced meanwhile: the line with `BG=1`, then `sleep:420 redeploy wait`. The runner's ALB numbers contain the waits.

Every step except `sleep` ends with a line `OUTCOME {json}`: `ok`, `failed`, `refused`, `skipped`, `timed_out` or
`inconclusive`. The last line and the exit code give the whole plan: 0 passed, 1 not passed, 3 inconclusive. The
`failover` line carries, in UTC, the request, the database available again, the API's first missed answer and its
recovery (the first good `/health/ready` of a full minute without a miss), and `api_after_db_s`, which must be at
most 120. An answer counts from when it arrived, the database from when it was asked, so a slow call never makes that
number smaller. The database is asked about every three seconds, so the number can be a few seconds too small. The
line also counts the load balancer's `unhealthy` events and the pools the API replaced itself, which tells a
self-repair from ECS replacing stuck tasks. When the API is not ready before the drill, no failover is forced. When
the database was never seen away or the API never missed an answer, the drill is inconclusive, not passed. Latency
and traffic back at normal are read from the `metrics.txt` lines of the background run (one point a minute).
Test: `node --test loadtest/runner/run-plan.test.mjs` (fake clock, no AWS).

The runner's role may only start, watch and stop this cluster's api and k6 tasks, pass the stack's execution role to
ECS, read the stack's log group and metrics, redeploy the API service and fail over the stack's database. The guard's
role may only scale the API service to 0, list and stop this cluster's tasks, and stop the database.

## Local try-out (no AWS)

```bash
# Postgres 16 + Redis on localhost, schema migrated, API built (pnpm --filter @familyshield/api run build)
export DATABASE_URL=postgresql://postgres@localhost:5432/osra JWT_SECRET=<any> VAULT_KEY=$(openssl rand -base64 32)
OSRA_DEPLOYMENT_SCOPE=loadtest LOADTEST_SEED_CONFIRM=synthetic-only LOADTEST_FAMILIES=200 \
  pnpm --filter @familyshield/api exec tsx scripts/loadtest-seed.ts
node loadtest/ai-stub/server.mjs &
OSRA_DEPLOYMENT_SCOPE=loadtest RATE_LIMIT_GLOBAL_MAX=1000000 AI_ENGINE_URL=http://localhost:8000 REDIS_URL=redis://localhost:6379 \
  node services/api/dist/server.js &
API=http://localhost:3000 node loadtest/smoke/node-smoke.mjs   # every call in the mix, expect all 2xx
API=http://localhost:3000 node loadtest/smoke/ws-smoke.mjs     # pause -> phone acks -> other parent's frame
k6 run -e BASE_URL=http://localhost:3000 -e FAMILIES=200 -e SCENARIO=smoke -e DURATION=1m loadtest/k6/family-mix.js
```

## Sunday run (UAE times)

| Time | Step | Who |
|---|---|---|
| 10:00 | `loadtest.sh up -auto-approve` from a separate worktree (about 25 min: RDS Multi-AZ) | Codex |
| 10:30 | `loadtest.sh seed 10000` | Claude |
| 10:45 | `run smoke 1000 1`, then `run steady 1000 1` (T1, 150 req/s) | Claude |
| 11:30 | `run steady 10000 2` (T2, 1,500 req/s) | Claude |
| 12:15 | `run push_outage 10000 3`, `run storm 10000 2`, `run parent_rush 10000 2`, `run signup 10000 2`, `run sockets 10000 1` | Claude |
| 14:30 | If a tier failed: step one size up (API count, RDS class), re-run that tier only, note the step | Claude + Codex |
| by 17:00 | Stop. `loadtest.sh down -auto-approve`; confirm nothing named `osra-loadtest-*` is left | Codex, Claude checks |
| 20:00 | Report to Karim | Claude |

Stop at once and tear down if the Budget alert fires (US$40 = 80% of the cap) or anything named `osra-staging-*`
changes.

## Pass / fail

k6 thresholds: 5xx under 0.1%, device p95 < 300 ms and p99 < 1 s, parent p95 < 500 ms, parent action to the other
parent's WebSocket frame p95 < 2 s. From CloudWatch at the target: API CPU < 60%, RDS CPU < 60%, DB connections < 80%
of max, Valkey CPU < 50%, autoscaling within 3 minutes of a ramp.
