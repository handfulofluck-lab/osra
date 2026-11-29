### Added
- **Staging email-verification fixture (#1305 item 12, #1319 Task 6).** `POST /v1/staging/email-verification/verify` lets a
  signed-in staging QA parent mark their *own* address verified and retires their live links, so the probe, the e2e run and the
  Monday two-phone test can reach the family screens without a real inbox. It fails closed: it needs
  `STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED=true`, `OSRA_DEPLOYMENT_SCOPE=staging` and a region other than `eu-central-1`,
  checked at boot (the route is not mounted otherwise) and again on every request (a plain 404, before authentication).
- `scripts/check-production-taskdef.mjs`: `STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED` is FORBIDDEN in production, with a selftest case
  (`OSRA_DEPLOYMENT_SCOPE` already was).

### Changed
- `qa-probe.mjs` and `e2e.mjs` follow the non-enumerating registration: `register` → `202 { accepted, verificationRequired }` with no
  token, then `login`, then the staging fixture. Probe check A3 now requires a duplicate registration to answer exactly like a new one
  (acknowledged rename in `scripts/probe-gate-acks.json`). To run the probe locally, start the API with the two staging variables set.
- `scripts/hardware/scenario-family.mjs` (the hardware-test family runner) follows the same flow: `202` → `login` → staging
  fixture, and still accepts a pre-ADR-0051 server's `201` with a token. The CI API container in `api-image.yml` arms the
  fixture the way staging does, so the live create-and-erase case keeps running.
