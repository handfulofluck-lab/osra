/**
 * Production refuses to start when a setting it can't work safely without is missing or weak (gate #637).
 * A server that starts and then fails one request at a time is worse than one that doesn't start: a refused
 * new task never takes traffic, and the old one keeps running (infra/terraform/env/ecs.tf).
 *
 * Staging, the load test and the CI image check run with NODE_ENV=production too, so they are checked as well.
 * One difference: those stacks have no service credential. INTERNAL_HMAC_SECRET is asked for everywhere except
 * under their two OSRA_DEPLOYMENT_SCOPE values, and where Terraform says OSRA_NO_SERVICE_CREDENTIAL=1: a staging
 * stack without its optional parts names no scope. The live task may carry neither
 * (scripts/check-production-taskdef.mjs), so it can't opt out. A credential that is only missing never excuses.
 *
 * A message names the setting only, never its value or its length.
 */
export const MIN_SIGNING_SECRET_LENGTH = 32;
const KNOWN_DEV_SECRETS = new Set(["dev-secret-change-me", "e2e-dev-secret"]);
const SCOPES_WITHOUT_SERVICE_CREDENTIAL = new Set(["staging", "loadtest"]);

export function assertStartSettings(env: NodeJS.ProcessEnv): void {
  const jwtSecret = env.JWT_SECRET?.trim() ?? "";
  const devSecret = jwtSecret === "" || KNOWN_DEV_SECRETS.has(jwtSecret);

  if (env.NODE_ENV !== "production") {
    if (devSecret) {
      console.warn("[security] JWT_SECRET is unset or a known dev value — set a strong secret before exposing this server");
    }
    return;
  }

  if (devSecret) throw new Error("JWT_SECRET must be set to a non-dev value in production");
  if (jwtSecret.length < MIN_SIGNING_SECRET_LENGTH) {
    throw new Error(`JWT_SECRET is too short for production: it needs at least ${MIN_SIGNING_SECRET_LENGTH} characters`);
  }
  if (!env.VAULT_KEY?.trim()) throw new Error("VAULT_KEY must be set in production (snippet vault encryption key)");
  if (!env.DATABASE_URL?.trim()) throw new Error("DATABASE_URL must be set in production");
  const excused =
    SCOPES_WITHOUT_SERVICE_CREDENTIAL.has(env.OSRA_DEPLOYMENT_SCOPE ?? "") || env.OSRA_NO_SERVICE_CREDENTIAL === "1";
  if (!excused && !env.INTERNAL_HMAC_SECRET?.trim()) {
    throw new Error("INTERNAL_HMAC_SECRET must be set in production (service credential)");
  }
}
