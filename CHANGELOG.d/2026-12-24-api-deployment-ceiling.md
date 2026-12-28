### Infrastructure: API tasks and deployments stay within the database's connections (#1400)
- Production deployments start at most half as many extra API tasks instead of doubling them (`api_deployment_maximum_percent`, 150 in the production example). Staging is unchanged.
- The production example allows 5 API tasks, not 20: 20 would need more connections than its database allows.
