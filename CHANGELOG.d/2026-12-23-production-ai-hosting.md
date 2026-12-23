### Infrastructure — a private home for OSRA's own models in production (#1963)
- Terraform for production's AI service: subnets with no internet route, a role that only reads released models,
  a pinned image and release record, and health that depends on the models proving themselves (ADR-0077).
- A versioned private store for released model archives, and a publish workflow for the service's image.
- `check-production-taskdef.mjs` also checks the AI service's task definition, and that the approval file it
  pins names the release record in the checkout and the image that runs. Without an approval no AI task serves.
- Nothing is created until `ai_engine_enabled` and `ai_engine` are set for production.
- Runbook: the e-mail proof before the first real family, and how support frees an address that SES has blocked.
