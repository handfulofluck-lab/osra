import { createHash } from "node:crypto";

/**
 * Who may create an account (#637: before the live server opens, "nobody else can sign up").
 *
 * `SIGNUP_ALLOWED_SHA256` holds SHA-256 digests of the allowed addresses (trimmed, lower case), separated by
 * commas, or the single word `open`. Digests keep the addresses out of the task definition.
 *
 * - Not set: sign-up is open. That is staging, CI and a developer's machine. Production cannot leave it out:
 *   Terraform's production guard and `scripts/check-production-taskdef.mjs` both refuse.
 * - `open`: sign-up is open, on purpose.
 * - Anything else: only a listed address. A value nobody can match (empty, misspelt) lets nobody in.
 *
 * It limits creating an account and nothing else: accounts that exist keep signing in, and pairing needs one.
 */
export const SIGNUP_ALLOWED = "SIGNUP_ALLOWED_SHA256";

export function signupAllowed(email: string, env: NodeJS.ProcessEnv = process.env): boolean {
  const raw = env[SIGNUP_ALLOWED];
  if (raw === undefined || raw === "open") return true;
  const digest = createHash("sha256").update(email.trim().toLowerCase()).digest("hex");
  return raw.split(",").some((entry) => entry.trim() === digest);
}
