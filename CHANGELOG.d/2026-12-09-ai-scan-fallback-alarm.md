### API + infra — an alarm when chat scans silently lose the AI (9 Dec)
- On 9 Dec the staging AI engine refused every call for about 5 hours (model pins missing from a task definition). The API quietly fell back to keyword rules and nothing alarmed.
- The API now logs one warn line (`social AI scan fell back to rules`, `aiFallback: true`, no text or ids) per scan the AI was expected to score but returned no verdict.
- `infra/terraform/env/ai_scoring_alarms.tf` counts those lines and alarms on the environment's alarm topic at 3+ in 5 minutes (production and any env with `alarms_enabled`). Staging already has an equivalent hand-made alarm on the engine log (`osra-staging-ai-unavailable`, `osra-staging-ai-fallback-to-rules`, topic `osra-staging-ai-alerts` to support@).
