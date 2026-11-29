/**
 * #1319 Task 6 / ADR-0051: the staging email-verification fixture.
 *
 * The staging QA run (probe, e2e, the Monday two-phone test) registers fresh parents whose mailboxes it
 * cannot open. This switch lets such a parent mark their *own* address verified through an authenticated
 * call, so the run reaches the family screens without a real inbox.
 *
 * It fails closed. All of these must hold, read on every request:
 * - `STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED` is exactly `"true"`;
 * - `OSRA_DEPLOYMENT_SCOPE` is exactly `"staging"` (staging runs `NODE_ENV=production`, so the node
 *   environment alone cannot tell the two apart; the scope variable is FORBIDDEN in production);
 * - `AWS_REGION` is not `eu-central-1`, the production region (ADR-0030), as a second, independent fence.
 *
 * Both switch variables are in `scripts/check-production-taskdef.mjs` FORBIDDEN, so a production task
 * definition that carries either one is a finding before it can deploy.
 */
export const STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH = "STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED";
const PRODUCTION_REGION = "eu-central-1";

export function stagingEmailVerificationFixtureEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  if (env[STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH] !== "true") return false;
  if (env.OSRA_DEPLOYMENT_SCOPE !== "staging") return false;
  if (env.AWS_REGION === PRODUCTION_REGION || env.AWS_DEFAULT_REGION === PRODUCTION_REGION) return false;
  return true;
}
