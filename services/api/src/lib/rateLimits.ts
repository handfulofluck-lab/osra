import { BlockList, isIP } from "node:net";
import type { FastifyInstance } from "fastify";
import rateLimit from "@fastify/rate-limit";
import type { Redis } from "ioredis";

/**
 * Rate limits for the whole API, in one place so `server.ts`, the routes and the tests agree (plan 2.7).
 *
 * Every bucket keys on `req.ip` (the global bucket keys a verified device token on its device, #1398), so behind a load balancer the client address must come from
 * `X-Forwarded-For` (`trustProxyFromEnv`), and every API task must count in the same place (Redis),
 * or two tasks each allow the full limit.
 *
 * Failure mode when Redis is unreachable:
 * - the global bucket fails **open** (`skipOnError: true`): a short Redis outage must not turn every
 *   request into an error. It opens nothing a parent could use, because since #349 an authenticated
 *   parent request needs Redis for the revocation checks anyway;
 * - the auth bucket and the pairing-claim bucket fail **closed** (`skipOnError: false`): they are the
 *   brakes on password and pairing-code guessing, so without a count they refuse.
 */

/** Every route that names no bucket of its own. */
export const GLOBAL_RATE_LIMIT = { max: 200, timeWindow: "1 minute", skipOnError: true } as const;

/**
 * Route buckets that omit `keyGenerator` inherit the plugin's, which keys a verified device token on its
 * device (#1398). The guessing brakes must stay per address, so they name the address key explicitly:
 * otherwise each device token held (even a revoked one, until it expires) would buy a fresh budget.
 */
const byAddress = (req: { ip: string }) => req.ip;

/** register, login, MFA and MFA reset (`routes/auth.ts`): the password- and code-guessing brake. */
export const AUTH_RATE_LIMIT = { max: 20, timeWindow: "1 minute", skipOnError: false, keyGenerator: byAddress } as const;

/** `POST /v1/devices/pair/claim`: unauthenticated, and the only place a pairing code is tried. */
export const PAIR_CLAIM_RATE_LIMIT = { max: 10, timeWindow: "1 minute", skipOnError: false, keyGenerator: byAddress } as const;

/**
 * `POST /v1/devices/pair/claims/:claimId/poll`: the claiming phone asks every 2 s whether the parent has
 * decided (plan 2.7). The bucket is per claim, not per address, so polls for one claim from many
 * addresses share it; it leaves room for the phone's cadence (30 a minute) and fails closed like the
 * claim it follows. Wrong secrets are bounded separately: ten burn the claim (`lib/pairApproval.ts`).
 */
export const PAIR_POLL_RATE_LIMIT = {
  max: 60,
  timeWindow: "1 minute",
  skipOnError: false,
  keyGenerator: (req: { params?: unknown; ip: string }) =>
    `pairpoll:${(req.params as { claimId?: string } | undefined)?.claimId ?? req.ip}`,
} as const;

/** Redis key prefix for the limiter's counters; each key expires with its window. */
export const RATE_LIMIT_KEY_PREFIX = "rl:";

/** Where our own load balancer can sit: the VPC's private ranges, or the same machine. */
const OWN_NETWORK = new BlockList();
OWN_NETWORK.addSubnet("10.0.0.0", 8);
OWN_NETWORK.addSubnet("172.16.0.0", 12);
OWN_NETWORK.addSubnet("192.168.0.0", 16);
OWN_NETWORK.addSubnet("127.0.0.0", 8);
OWN_NETWORK.addAddress("::1", "ipv6");
OWN_NETWORK.addSubnet("fc00::", 7, "ipv6");

function inOwnNetwork(address: string | undefined): boolean {
  const plain = (address ?? "").replace(/^::ffff:(?=\d+\.)/i, ""); // an IPv4 peer on a dual-stack socket
  const version = isIP(plain);
  return version !== 0 && OWN_NETWORK.check(plain, version === 6 ? "ipv6" : "ipv4");
}

/**
 * Fastify's `trustProxy` from `TRUST_PROXY`: the number of proxy hops in front of the API.
 *
 * Only a hop count is accepted. Fastify then takes the client address from the entry that many hops
 * from the right of `X-Forwarded-For`, which the nearest proxy wrote itself, so a caller cannot pick
 * its own bucket by sending the header. `true` would trust the leftmost entry, which the caller
 * controls, and is refused. Unset or empty trusts nothing (the API is reached directly, as in local
 * development and the test suites).
 *
 * Fastify 5 no longer takes the count itself: it would trust nobody, so all phones behind the load balancer
 * would share one address and one budget. This returns the same rule as a function, and adds the check that
 * Fastify asks for: the header counts only when the direct peer is in our own network.
 */
export function trustProxyFromEnv(
  value: string | undefined = process.env.TRUST_PROXY,
): false | ((address: string, hop: number) => boolean) {
  const raw = value?.trim();
  if (!raw) return false;
  if (!/^\d+$/.test(raw)) {
    throw new Error(`TRUST_PROXY must be a hop count (for example 1 behind the ALB), got "${raw}"`);
  }
  const hops = Number(raw);
  if (hops === 0) return false;
  return (address, hop) => hop < hops && (hop > 0 || inOwnNetwork(address));
}

/**
 * The global bucket's `max`, which only a load-test stack may raise (load-test plan, 27 Nov 2026).
 *
 * A load test sends thousands of simulated phones from a handful of generator addresses, so the per-address
 * bucket would turn the test into a measurement of the limiter. `RATE_LIMIT_GLOBAL_MAX` is honoured only when
 * `OSRA_DEPLOYMENT_SCOPE=loadtest`, which only the load-test Terraform sets (its production guard refuses
 * `loadtest_mode`). Anywhere else the value is ignored with a warning, so a stray variable on staging or
 * production cannot open the limit. The auth and pairing buckets are never changed.
 */
export function globalRateLimitMax(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.RATE_LIMIT_GLOBAL_MAX?.trim();
  if (!raw) return GLOBAL_RATE_LIMIT.max;
  if (env.OSRA_DEPLOYMENT_SCOPE !== "loadtest") {
    console.warn("[rate-limit] RATE_LIMIT_GLOBAL_MAX ignored: only a load-test stack (OSRA_DEPLOYMENT_SCOPE=loadtest) may raise it");
    return GLOBAL_RATE_LIMIT.max;
  }
  if (!/^\d+$/.test(raw) || Number(raw) < GLOBAL_RATE_LIMIT.max) {
    throw new Error(`RATE_LIMIT_GLOBAL_MAX must be a whole number of at least ${GLOBAL_RATE_LIMIT.max}, got "${raw}"`);
  }
  return Number(raw);
}

/**
 * The global bucket's key (#1398): one bucket per child device for a request carrying a valid device token,
 * otherwise one per client address.
 *
 * Per-address limits punish phones behind a mobile carrier's NAT or a school network, where hundreds of
 * children share one address; the load test (#1281) flagged it. A device bucket is used only when the token's
 * signature verifies, so a caller cannot mint fresh buckets with made-up tokens: an unverifiable token
 * stays in its address's bucket. Parent tokens keep the address bucket as before.
 */
export function globalRateLimitKey(
  req: { headers: Record<string, string | string[] | undefined>; ip: string },
  verify: (token: string) => unknown,
): string {
  const header = req.headers.authorization;
  if (typeof header === "string" && header.startsWith("Bearer ")) {
    try {
      const claims = verify(header.slice(7)) as { role?: unknown; deviceId?: unknown } | null;
      if (claims && claims.role === "device" && typeof claims.deviceId === "string" && claims.deviceId) {
        return `dev:${claims.deviceId}`;
      }
    } catch {
      // Invalid or expired: fall through to the address bucket; the route answers 401.
    }
  }
  return req.ip;
}

/** Register the limiter with its counters in Redis; the routes add their own buckets via `config`. */
export async function registerRateLimits(app: FastifyInstance, redis: Redis, env: NodeJS.ProcessEnv = process.env): Promise<void> {
  // `app.jwt` exists when @fastify/jwt is registered first (server.ts); without it every request keys on the address.
  const jwt = (app as unknown as { jwt?: { verify: (t: string) => unknown } }).jwt;
  const verify = jwt ? (t: string) => jwt.verify(t) : () => null;
  await app.register(rateLimit, {
    ...GLOBAL_RATE_LIMIT,
    max: globalRateLimitMax(env),
    redis,
    nameSpace: RATE_LIMIT_KEY_PREFIX,
    keyGenerator: (req) => globalRateLimitKey(req as never, verify),
  });
}
