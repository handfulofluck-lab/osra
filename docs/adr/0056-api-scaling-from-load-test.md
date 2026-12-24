# ADR-0056: API scaling settings from the 29 Nov – 1 Dec 2026 load test

- **Status:** proposed
- **Date:** 2026-12-02
- **Deciders:** Claude (architecture), Karim (cost)
- **Supersedes:** nothing. It refines the scaling numbers in [ADR-0028](0028-hosting-regions-and-scaling.md).

## Context

ADR-0028 set the API's autoscaling as a staging-sized guess: 2–6 tasks in production, scaling on CPU
(60%) and on 1,000 load-balancer requests per task per minute. The load test (29 Nov – 1 Dec 2026,
throw-away stack, 1 vCPU / 2 GB tasks, db.m7g.xlarge) produced measured numbers:

| Measurement | Value |
|---|---|
| Healthy throughput per task | about 70 req/s at 50–58% CPU (10,000 families, 30 tasks, p95 0.3 s) |
| Ceiling of 30 tasks + db.m7g.xlarge | about 3,600 req/s; the database at 95–100% CPU was the limit |
| Scale-out from 2 to 30 tasks | about 5 minutes; p95 sat at 42–46 s meanwhile |
| Planned peak per family | 0.1 req/s (the test ran 1.5× that) |

Three things follow:

- 1,000 requests per task per minute (17 req/s) is about a quarter of what a task handles. It scales out
  early, which is safe but costs more than it needs to.
- A ceiling of 6 tasks carries only about 2,500 families at the planned peak. That is too low past launch.
- A sharp rise outruns autoscaling. The minimum count is the only defence that is already in place
  when the rise starts.

## Decision

1. **Scale on requests at 2,400 per task per minute (40 req/s)**, about 60% of a task's measured healthy
   throughput, alongside the CPU target of 60%. Whichever wants more tasks wins. The value is a new
   variable, `api_requests_per_target`. Its default stays 1,000 for staging and the load-test stack;
   production sets 2,400.
2. **Size the task range from expected traffic, not a fixed 2–6:**
   - `api_max_count` = expected peak req/s ÷ 40 × 1.5, rounded up.
   - `api_min_count` = at least 2 (ADR-0028), and at least a third of the expected peak tasks.

   The production example moves to **2–20** for launch, which carries up to about 5,000 families at peak.
   The `api-at-max-tasks` alarm (load-test alarms PR) says when to raise it.
3. **Fargate quota follows the ceiling.** A deploy briefly runs up to twice the tasks
   (`deployment_maximum_percent` 200). The production account's Fargate vCPU quota must therefore be at
   least 2 × `api_max_count` × task vCPU, plus room for one-off tasks: 48 vCPU for a ceiling of 20.
4. **Re-test before raising the ceiling past 30.** Above about 20,000 families the database is the
   limit, not the API tasks. More tasks only add connections, at 10 each.

## Alternatives considered

- **Keep 1,000 requests per task.** Rejected. It is safe but scales out about 2.4× earlier than needed,
  and that is the largest avoidable line on the bill at every tier.
- **Scheduled scaling ahead of known peaks.** Deferred. There is no real traffic yet to learn the daily
  shape from. Revisit after a month of production data. The minimum count does the job until then.
- **Step scaling instead of target tracking.** Rejected for now. Target tracking on two metrics reacted
  within a minute in the test; the 5-minute ramp was task start-up time, which step scaling does not fix.
- **Bigger tasks (2 vCPU).** Not chosen. Node uses one core per process, so a second vCPU mostly idles
  unless the API runs a cluster of workers.

## Consequences

- Fewer tasks at any given load than with 1,000 req/target: lower cost, but less spare room when a surge
  arrives. Load shedding (fast 503 + Retry-After) covers the gap while new tasks start.
- The production ceiling of 20 needs the Fargate quota raised before launch (item 8 of the load-test follow-up).
- **Still open, and not settled here:** the production database is `db.t4g.small`. On 29 Nov that size
  hit 99% CPU at 1,000 families, before the hot-path indexes (#1324) existed. Whether it is enough at
  launch with the indexes must be measured in the Sat 5 Dec re-test. Changing the size is a cost decision
  for Karim.
