### API — a briefly busy database answers 503, not 400, so apps retry
- The global error handler maps transient Prisma errors (P2028 could not start a transaction in time, P2024 pool timeout, P1001/P1002/P1008/P1017 connection loss, and initialization errors) to `503 temporarily_unavailable`. The 29 Nov 2026 load test found 14–16% of parent pause/resume calls failing as `400 invalid_input` under load, which the parent app does not retry (#162) and the ALB 5xx alarm never saw.
- Parent pause/resume (`requestChildInternet`) waits up to 5 s for a connection instead of Prisma's default 2 s.
