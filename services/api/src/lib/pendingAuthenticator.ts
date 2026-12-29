import { randomUUID } from "node:crypto";
import { getRedis } from "../redis.js";
import { AUTH_RATE_LIMIT } from "./rateLimits.js";
import { decryptSecret, encryptSecret } from "./secretVault.js";

/**
 * #894: a new authenticator waits here until the parent has typed a code from it. Until then the one in the
 * account, if there is one, is the only one that counts, everywhere.
 *
 * It waits 15 minutes, belongs to the session (or recovery token) that asked for it, and a second request
 * replaces the first. It is stored encrypted, like the one in the account.
 */
export const PENDING_AUTHENTICATOR_TTL_SECONDS = 15 * 60;

const pendingKey = (parentId: string) => `mfa:pending:${parentId}`;

export interface PendingAuthenticator {
  secret: string;
  /** The stored value, so that only this very one can be used up. */
  stored: string;
}

export async function storePendingAuthenticator(parentId: string, jti: string | undefined, secret: string): Promise<void> {
  // The id makes every stored value different, so a request never uses up its successor.
  const stored = JSON.stringify({ id: randomUUID(), jti: jti ?? null, secret: encryptSecret(secret) });
  await getRedis().set(pendingKey(parentId), stored, "EX", PENDING_AUTHENTICATOR_TTL_SECONDS);
}

export async function readPendingAuthenticator(parentId: string, jti: string | undefined): Promise<PendingAuthenticator | null> {
  const stored = await getRedis().get(pendingKey(parentId));
  if (!stored) return null;
  const value = JSON.parse(stored) as { jti: string | null; secret: string };
  const secret = value.jti === (jti ?? null) ? decryptSecret(value.secret) : null;
  return secret ? { secret, stored } : null;
}

/** True for exactly one caller. Redis 5 has no GETDEL, hence the script. */
export async function takePendingAuthenticator(parentId: string, pending: PendingAuthenticator): Promise<boolean> {
  const taken = await getRedis().eval(
    "-- osra:take-pending-authenticator\nif redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('DEL', KEYS[1]) else return 0 end",
    1,
    pendingKey(parentId),
    pending.stored,
  );
  return Number(taken) === 1;
}

/** After a database error: the parent can type a code again. Never over a newer one. */
export async function putBackPendingAuthenticator(parentId: string, pending: PendingAuthenticator): Promise<void> {
  await getRedis().set(pendingKey(parentId), pending.stored, "EX", PENDING_AUTHENTICATOR_TTL_SECONDS, "NX");
}

/**
 * Wrong proofs for a change of the second step: one count per parent for all routes that ask for one, with the
 * numbers of sign-in. It comes on top of each route's own limit per address.
 *
 * A try is counted before it is checked and given back when it was right, so tries at the same moment can't slip past.
 */
const proofKey = (parentId: string) => `mfa:proof:${parentId}`;
const PROOF_WINDOW_SECONDS = 60;

export async function takeProofAttempt(parentId: string): Promise<boolean> {
  const used = await getRedis().eval(
    "-- osra:take-proof-attempt\nlocal n = redis.call('INCR', KEYS[1]) if n == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end return n",
    1,
    proofKey(parentId),
    String(PROOF_WINDOW_SECONDS),
  );
  return Number(used) <= AUTH_RATE_LIMIT.max;
}

export async function returnProofAttempt(parentId: string): Promise<void> {
  await getRedis().eval(
    "-- osra:return-proof-attempt\nif redis.call('EXISTS', KEYS[1]) == 1 then return redis.call('DECR', KEYS[1]) end return 0",
    1,
    proofKey(parentId),
  );
}
