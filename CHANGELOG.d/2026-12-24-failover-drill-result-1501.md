### Load test: the failover drill says whether it passed (#1501)
- The runner inside AWS measures when the database and the API are back after a forced failover, and ends with passed, not passed or inconclusive. Before, it said "done" even when the failover was refused, skipped or never finished.
- It does not force a failover when the API is not ready beforehand.
- The production example allows 6 API tasks, not 20: 20 would need more connections than its database allows.
- Production deployments start at most half as many extra tasks instead of doubling them (`api_deployment_maximum_percent`), so a failover in the middle of one needs fewer connections. Staging is unchanged.
