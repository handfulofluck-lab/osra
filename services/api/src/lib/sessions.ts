import { randomBytes } from "node:crypto";
import type { FastifyInstance } from "fastify";
import type { Prisma } from "@prisma/client";
import type { Redis } from "ioredis";
import { getRedis } from "../redis.js";
import { prisma } from "../db.js";

/**
 * Parent session controls (ADR-0014, Phase 2d; revocation generation ADR-0025 / #117; durability
 * ADR-0032 / roadmap 2.7).
 *
 * Every parent access token carries a `jti`, so a single token can be revoked
 * (`revoked:token:<jti>`), and an `sv` — the parent's sessions version read from
 * `auth:session-version:<parentId>` when the token is minted. `revokeAllRefreshTokens` increments
 * that counter, so password reset, MFA enable, logout-all and the theft response kill every token
 * minted before the revocation, **including one minted in the same wall-clock second** (#117).
 *
 * The counter is deliberate: the old `auth:invalid-before:<parentId>` epoch compared
 * second-resolution `iat` values, so a token minted in the revocation second survived (`<`), and
 * making it inclusive (`<=`) would still leave a clock-skew hole between the minting and revoking
 * instances. Integers in the shared Redis have neither problem.
 *
 * Since ADR-0032 neither the counter nor a single-logout record lives only in Redis: the counter is
 * `Parent.sessionVersion`, the logout is a `RevokedToken` row, and the Redis keys are caches the
 * database rebuilds on a miss. Before that, a restarted or evicted node handed a revoked parent
 * their sessions back, because a missing key read as "nothing was revoked".
 *
 * Tokens minted before #117 carry no `sv`; they are judged by the legacy epoch, now inclusively
 * (`iat <= epoch`), and revocation still writes that epoch for them. Drop the legacy branch once
 * no pre-#117 token can be live (one token lifetime, 7 days, after the last old instance is gone).
 */

export const PARENT_TOKEN_TTL = "7d";

export interface ParentClaims {
  sub: string;
  familyId: string;
  /** Always "parent" — the JWT role selects the parent surface; the family role is a separate claim. */
  role: "parent";
  /** owner | co-parent | guardian (the Parent row's `role`). */
  familyRole: string;
  jti: string;
  /** Sessions version at mint time (#117), compared with `auth:session-version:<sub>`. */
  sv: number;
}

/** The claims this module reads from a verified parent JWT (all optional: it may be a legacy token). */
export interface ParentSessionClaims {
  sub?: string;
  jti?: string;
  iat?: number;
  sv?: number;
}

export function newJti(): string {
  return randomBytes(16).toString("hex");
}

/**
 * Sign a parent access token. `expiresIn` defaults to the standard 7 days.
 *
 * `opts.sv` lets the caller supply a version it read (and checked) earlier in the same operation.
 * `/token/refresh` uses it so the version stamped into the token is the one that was compared with
 * the refresh record, not a second, later read (#158). Without it the version is read here.
 * The effective `sv` is returned so callers can stamp it into an accompanying refresh record.
 */
export async function signParentToken(
  app: FastifyInstance,
  parent: { id: string; familyId: string; role?: string | null },
  opts: { expiresIn?: string; jti?: string; sv?: number } = {},
): Promise<{ token: string; jti: string; sv: number }> {
  const jti = opts.jti ?? newJti();
  // Read the version at mint time: a concurrent revocation either lands before this read (and the
  // token is born current) or after it (and the token is born stale), never in between (#117).
  const sv = opts.sv ?? await currentSessionVersion(parent.id);
  // #442: a deleted parent's version is the tombstone, which no token may carry (it would sign as null).
  if (!Number.isFinite(sv)) throw new Error("parent_deleted: refusing to mint a token for a deleted account");
  const claims: ParentClaims = { sub: parent.id, familyId: parent.familyId, role: "parent", familyRole: parent.role ?? "owner", jti, sv };
  return { token: app.jwt.sign(claims, { expiresIn: opts.expiresIn ?? PARENT_TOKEN_TTL }), jti, sv };
}

/**
 * Is this JWT a session bearer credential? Purpose-scoped tokens (today the 15-minute
 * `password_reset` link) are valid only on the endpoint designed to consume them, never as a
 * general `Authorization: Bearer` — #146: a reset token reached `/mfa/enroll` and, with the
 * password the reset had just set, replaced the second factor.
 *
 * A session token has no `purpose`, or explicitly `purpose:"session"`.
 */
export function isBearerSession(claims: { purpose?: unknown } | null | undefined): boolean {
  return claims?.purpose === undefined || claims.purpose === "session";
}

export const invalidBeforeKey = (parentId: string) => `auth:invalid-before:${parentId}`;
export const sessionVersionKey = (parentId: string) => `auth:session-version:${parentId}`;
export const revokedTokenKey = (jti: string) => `revoked:token:${jti}`;

/**
 * How long a single-logout record lives: the 8 days ADR-0014 gave the key, longer than the 7-day
 * access token it kills, so a record can never expire under a token still presentable. The same
 * number is the `RevokedToken.expiresAt` horizon, so the Redis key and the row end together.
 */
export const REVOKED_TOKEN_TTL_SECONDS = 8 * 24 * 3600;

/**
 * The version marker of a parent whose account was deleted (#442, account deletion PR 1).
 *
 * A deleted parent has no `Parent` row, and a missing row used to read as version 0 — so a token
 * minted at `sv=0` stayed valid for its whole 7-day life after the account was gone. The tombstone
 * reads as a version no token can reach ([DELETED_SESSION_VERSION]), so every token of that parent is
 * refused, and it is written both by the deletion and by the next cold read that finds no row.
 */
export const DELETED_SESSION_MARKER = "deleted";

/** What the tombstone reads as: higher than any `sv` a token can carry. */
export const DELETED_SESSION_VERSION = Number.POSITIVE_INFINITY;

/**
 * Parse a stored version: the tombstone is [DELETED_SESSION_VERSION]; anything else absent,
 * non-numeric or negative means "nothing revoked".
 */
function parseVersion(raw: string | null): number {
  if (raw === DELETED_SESSION_MARKER) return DELETED_SESSION_VERSION;
  if (raw === null) return 0;
  const n = Number(raw);
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0;
}

/**
 * Read a parent's revocation state from the records, on a miss (ADR-0032).
 *
 * The `Parent.sessionVersion` column and the `RevokedToken` rows are the truth; Redis is a cache of
 * them. When the version key is missing — a restarted or evicted node, or a parent that never
 * revoked — this rebuilds it **and** that parent's unexpired single-logout keys, before anything
 * answers. That is what stops an eviction from resurrecting a session that was revoked (this
 * function used to have no fallback at all: a miss meant "0", meaning "nothing revoked").
 *
 * Write order matters twice:
 *  - the token keys before the version key, because the version key is this parent's "loaded"
 *    marker. A failure partway leaves the marker absent, so the next call loads again instead of
 *    trusting half a cache — and it rejects, which the caller answers as 5xx.
 *  - the marker with `SET NX`: a concurrent loader or revocation that already wrote it has a value
 *    at least as new, and must not be rolled back to the value this call read a moment earlier.
 *
 * The marker never has a TTL, even when the value is 0: an expiring marker would let the next call
 * skip the load while the token keys it was supposed to carry are gone.
 */
async function loadSessionState(parentId: string, redis: Redis): Promise<number> {
  const row = await prisma.parent.findUnique({ where: { id: parentId }, select: { sessionVersion: true } });
  // #442: no row means the account was deleted (or never existed), never "nothing revoked". The
  // tombstone overwrites whatever a racing writer put there: a number for a deleted parent is stale.
  if (!row) {
    await redis.set(sessionVersionKey(parentId), DELETED_SESSION_MARKER);
    return DELETED_SESSION_VERSION;
  }
  const version = typeof row?.sessionVersion === "number" ? row.sessionVersion : 0;
  const now = Date.now();
  const tokens = await prisma.revokedToken.findMany({
    where: { parentId, expiresAt: { gt: new Date(now) } },
    select: { jti: true, expiresAt: true },
  });
  for (const token of tokens) {
    const ttl = Math.ceil((new Date(token.expiresAt).getTime() - now) / 1000);
    if (ttl > 0) await redis.set(revokedTokenKey(token.jti), "1", "EX", ttl);
  }
  const stored = await redis.set(sessionVersionKey(parentId), String(version), "NX");
  if (stored === "OK") return version;
  // Another caller wrote the marker first: answer with what the cache now holds, never with the
  // value this call read before it. If it vanished again in between, the column read above is still
  // the answer — this function never returns 0 without having read the record.
  const settled = await redis.get(sessionVersionKey(parentId));
  return settled === null ? version : parseVersion(settled);
}

/**
 * The parent's current sessions version; no key means "read the record and rebuild the key".
 *
 * The key deliberately has no TTL. A version key that expired while a token minted at a higher
 * version was still valid would make that token look current again — a resurrection. One small
 * integer per parent that ever revoked is cheaper than that failure mode.
 *
 * A miss is **not** 0 any more (ADR-0032): it is a read of `Parent.sessionVersion` plus the load in
 * `loadSessionState`. Returning 0 without that read is the defect that let a restarted Redis hand a
 * revoked parent their sessions back.
 */
export async function currentSessionVersion(parentId: string): Promise<number> {
  const redis = getRedis();
  const raw = await redis.get(sessionVersionKey(parentId));
  if (raw !== null) return parseVersion(raw);
  return loadSessionState(parentId, redis);
}

/**
 * Invalidate every access token issued before this call for the parent.
 *
 * The counter bump is the authoritative revocation: any token minted before it carries a lower
 * `sv` and is refused, whatever the second on the clock (#117). The epoch below is written only
 * for tokens minted before the counter existed, which have no `sv` to compare.
 *
 * The bump is **not** best-effort (#158, #135). If either write fails, every token stays live, so
 * the function rejects and the caller answers 5xx rather than report a revocation that did not
 * happen. The legacy epoch is only a migration aid and stays best-effort — a failed write there
 * cannot keep an `sv` token alive.
 *
 * Durability (ADR-0032): the column is the record and the Redis key is its cache, so the column is
 * incremented before the cache write, and a failed column write never reaches Redis at all. The
 * cache is loaded from the column first when the key is missing — otherwise `INCRBY` on a cold key
 * would answer 1 while the column held N, and versions 1..N-1 would read as current again.
 *
 * If the `INCRBY` fails the marker is deleted before the error is rethrown (#349 review): a key that
 * still exists is never re-read, so leaving the old value behind would let the cache outvote the
 * column for as long as the node refused writes.
 */
const parentSessionLocks = new Map<string, Promise<void>>();

/**
 * Per-parent FIFO lock within this Node process, paired with `SELECT ... FOR NO KEY UPDATE` on `"Parent"`
 * inside `prisma.$transaction` for cross-instance serialization in PostgreSQL. Together they serialize
 * durable `Parent.sessionVersion` increments (+ `ParentPushToken` retirement) with `POST /v1/me/push-token`
 * registrations without wall-clock predicates or post-write rollbacks.
 */
export async function withParentSessionLock<T>(parentId: string, fn: () => Promise<T>): Promise<T> {
  const prev = parentSessionLocks.get(parentId) ?? Promise.resolve();
  let release!: () => void;
  const gate = new Promise<void>((resolve) => {
    release = resolve;
  });
  const queued = prev.then(() => gate);
  parentSessionLocks.set(parentId, queued);
  await prev;
  try {
    return await fn();
  } finally {
    release();
    if (parentSessionLocks.get(parentId) === queued) {
      parentSessionLocks.delete(parentId);
    }
  }
}

export interface InvalidateSessionsOptions {
  /**
   * Retire every `ParentPushToken` row of `parentId` older than the new `Parent.sessionVersion`
   * in the same atomic database transaction as the `Parent.sessionVersion` increment.
   */
  retirePushTokens?: boolean;
  /** Invoked immediately after the durable database transaction commits, with the new `sessionVersion`. */
  onDurableCommit?: (committedVersion: number) => void;
  /**
   * Writes that must commit **together with** the version bump, run inside the same transaction after the
   * `Parent` row lock and before the increment. A credential change (a new password hash) goes here, so no
   * reader can ever see the new credential with the old version, or the new version with the old credential
   * (osra-security#151). A throw rolls everything back, version included.
   */
  inTransaction?: (tx: Prisma.TransactionClient) => Promise<void>;
}

export const SESSION_VERSION_MISS_SENTINEL = "__MISS__";

/**
 * Atomic Lua monotonic floor for `auth:session-version:<parentId>`:
 *  - Preserves `DELETED_SESSION_MARKER` (`"deleted"`).
 *  - Preserves any cached integer generation already `>= floor` (no overshoot or rollback).
 *  - When `ARGV[2] ~= '1'` (`allowCreate = false`, warm path) and `KEYS[1]` is absent, returns
 *    `SESSION_VERSION_MISS_SENTINEL` (`"__MISS__"`) **without** creating `KEYS[1]`, forcing the
 *    caller to restore durable `RevokedToken` rows before initializing the marker (`ARGV[2] == '1'`).
 *  - When `ARGV[2] == '1'`, initializes an absent marker to `floor` (no TTL), and raises malformed
 *    non-integer, negative, or lower values to `floor`.
 */
export const SESSION_VERSION_FLOOR_SCRIPT = [
  "-- osra:session-version-floor",
  "local cur = redis.call('GET', KEYS[1])",
  `if cur == '${DELETED_SESSION_MARKER}' then return '${DELETED_SESSION_MARKER}' end`,
  "local floor = tonumber(ARGV[1])",
  "local allowCreate = ARGV[2] == '1'",
  "if cur == false then",
  "  if not allowCreate then",
  `    return '${SESSION_VERSION_MISS_SENTINEL}'`,
  "  end",
  "  if floor == 0 then",
  "    redis.call('SET', KEYS[1], '0')",
  "    return '0'",
  "  end",
  "  return tostring(redis.call('INCRBY', KEYS[1], floor))",
  "end",
  "local n = tonumber(cur)",
  "if n == nil or cur ~= tostring(math.floor(n)) or n < 0 then",
  "  redis.call('SET', KEYS[1], tostring(floor))",
  "  return tostring(floor)",
  "end",
  "local curFloor = math.floor(n)",
  "if curFloor < floor then",
  "  return tostring(redis.call('INCRBY', KEYS[1], floor - curFloor))",
  "end",
  "return cur",
].join("\n");

/**
 * Atomic conditional error cleanup for `auth:session-version:<parentId>`:
 *  - Uses only `GET` and `DEL` (permitted under Redis `noeviction` OOM).
 *  - Preserves `DELETED_SESSION_MARKER` (`"deleted"`) and any integer generation `>= floor`
 *    written concurrently before cleanup runs.
 *  - Deletes the key only if it still holds a stale generation `< floor` or malformed value.
 */
export const SESSION_VERSION_CLEANUP_BELOW_FLOOR_SCRIPT = [
  "-- osra:session-version-cleanup-below-floor",
  "local cur = redis.call('GET', KEYS[1])",
  `if cur == false or cur == '${DELETED_SESSION_MARKER}' then return 0 end`,
  "local floor = tonumber(ARGV[1])",
  "local n = tonumber(cur)",
  "if n == nil or cur ~= tostring(math.floor(n)) or n < floor then",
  "  return redis.call('DEL', KEYS[1])",
  "end",
  "return 0",
].join("\n");

async function restoreDurableRevokedTokensForParent(redis: Redis, parentId: string): Promise<void> {
  const now = Date.now();
  const tokens = (await prisma.revokedToken.findMany({
    where: { parentId, expiresAt: { gt: new Date(now) } },
    select: { jti: true, expiresAt: true },
  })) ?? [];
  for (const token of tokens) {
    const ttl = Math.ceil((new Date(token.expiresAt).getTime() - now) / 1000);
    if (ttl > 0) await redis.set(revokedTokenKey(token.jti), "1", "EX", ttl);
  }
}

async function applySessionVersionFloor(
  redis: Redis,
  parentId: string,
  committedVersion: number,
): Promise<"deleted" | "updated"> {
  const floor = Math.max(0, Math.floor(committedVersion));
  const key = sessionVersionKey(parentId);
  const warm = await redis.eval(SESSION_VERSION_FLOOR_SCRIPT, 1, key, String(floor), "0");
  if (warm === DELETED_SESSION_MARKER) return "deleted";
  if (warm !== SESSION_VERSION_MISS_SENTINEL) return "updated";
  // Warm Lua probe saw an absent marker without creating `key`. Restore durable `RevokedToken`
  // single-logout keys first; only after restoration succeeds may `allowCreate = '1'` create `key`.
  await restoreDurableRevokedTokensForParent(redis, parentId);
  const initialized = await redis.eval(SESSION_VERSION_FLOOR_SCRIPT, 1, key, String(floor), "1");
  return initialized === DELETED_SESSION_MARKER ? "deleted" : "updated";
}

async function cleanupSessionVersionBelowFloor(
  redis: Redis,
  parentId: string,
  committedVersion: number,
): Promise<void> {
  const floor = Math.max(0, Math.floor(committedVersion));
  await redis
    .eval(SESSION_VERSION_CLEANUP_BELOW_FLOOR_SCRIPT, 1, sessionVersionKey(parentId), String(floor))
    .catch(() => {});
}

/**
 * Reconcile `auth:session-version:<parentId>` after a confirmed durable `Parent.sessionVersion` increment
 * committed alongside one-time recovery codes (`/v1/auth/mfa/verify`).
 *
 * Uses `committedVersion` as an atomic Lua monotonic floor (`SESSION_VERSION_FLOOR_SCRIPT`):
 *  - Preserves `DELETED_SESSION_MARKER` (`"deleted"`).
 *  - Preserves any cached generation already rebuilt at or above `committedVersion`.
 *  - On a cold/missing cache entry, loads unexpired `RevokedToken` single-logout keys first (ADR-0032
 *    marker invariant) before atomically applying the floor.
 *  - If Redis refuses writes (`OOM` under `noeviction`), conditionally deletes stale `< committedVersion`
 *    markers via `SESSION_VERSION_CLEANUP_BELOW_FLOOR_SCRIPT` (preserving `"deleted"` and `>= committedVersion`)
 *    without discarding the caller's recovery codes.
 */
export async function reconcileSessionVersionCacheAfterCommit(
  parentId: string,
  committedVersion: number,
  nowSeconds = Math.floor(Date.now() / 1000),
): Promise<void> {
  if (!Number.isFinite(committedVersion)) return;
  const redis = getRedis();
  let outcome: "deleted" | "updated";
  try {
    outcome = await applySessionVersionFloor(redis, parentId, committedVersion);
  } catch {
    await cleanupSessionVersionBelowFloor(redis, parentId, committedVersion);
    return;
  }
  if (outcome === "deleted") return;
  await redis.set(invalidBeforeKey(parentId), String(nowSeconds), "EX", 8 * 24 * 3600).catch(() => {});
}

export async function invalidateSessionsBefore(
  parentId: string,
  nowSeconds = Math.floor(Date.now() / 1000),
  opts: InvalidateSessionsOptions = {},
): Promise<number | null> {
  const redis = getRedis();
  const cached = await redis.get(sessionVersionKey(parentId));
  // #442: a tombstoned parent is revoked for good and has no row to increment.
  if (cached === DELETED_SESSION_MARKER) return null;
  const priorVersion = cached === null ? await loadSessionState(parentId, redis) : parseVersion(cached);
  if (priorVersion === DELETED_SESSION_VERSION) return null;
  const committedVersion = await withParentSessionLock(parentId, async () =>
    prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT 1 FROM "Parent" WHERE "id" = ${parentId} FOR NO KEY UPDATE`;
      if (opts.inTransaction) await opts.inTransaction(tx);
      const updated = await tx.parent.update({ where: { id: parentId }, data: { sessionVersion: { increment: 1 } } });
      const nextVersion = typeof (updated as { sessionVersion?: unknown } | null)?.sessionVersion === "number"
        ? (updated as { sessionVersion: number }).sessionVersion
        : priorVersion + 1;
      if (opts.retirePushTokens) {
        await tx.parentPushToken.deleteMany({
          where: { parentId, sessionVersion: { lt: nextVersion } },
        });
      }
      return nextVersion;
    }),
  );
  opts.onDurableCommit?.(committedVersion);
  let outcome: "deleted" | "updated";
  try {
    outcome = await applySessionVersionFloor(redis, parentId, committedVersion);
  } catch (err) {
    // Conditionally drop the marker only if it still sits below `committedVersion` (preserving
    // `DELETED_SESSION_MARKER` and any newer generation written concurrently). `GET` and `DEL`
    // both execute under `noeviction` OOM so stale markers never outvote Postgres.
    await cleanupSessionVersionBelowFloor(redis, parentId, committedVersion);
    throw err;
  }
  if (outcome !== "deleted") {
    await redis.set(invalidBeforeKey(parentId), String(nowSeconds), "EX", 8 * 24 * 3600).catch(() => {});
  }
  return committedVersion;
}

export interface RegisterParentPushTokenInput {
  user: ParentSessionClaims & { sub: string };
  token: string;
  platform: "android" | "ios" | "web";
  appVersion?: string;
}

async function isSessionLiveForLockedParent(
  tx: Prisma.TransactionClient,
  user: ParentSessionClaims & { sub: string },
  durableVersion: number,
): Promise<boolean> {
  if (typeof user.sv === "number") {
    if (user.sv < durableVersion) return false;
  } else if (durableVersion > 0) {
    // Durable generation check for legacy `sv`-less claims: once `Parent.sessionVersion` has advanced
    // past 0, a claim without `sv` cannot prove post-revocation issuance and is durably refused without
    // relying on Redis `invalid-before`, and is never stamped with a nonzero `durableVersion`.
    return false;
  }
  if (user.jti) {
    const revokedRow = await tx.revokedToken.findUnique({
      where: { jti: user.jti },
      select: { expiresAt: true },
    });
    if (revokedRow?.expiresAt && new Date(revokedRow.expiresAt).getTime() > Date.now()) {
      return false;
    }
  }
  const redis = getRedis();
  try {
    const rawVersion = await redis.get(sessionVersionKey(user.sub));
    if (rawVersion === DELETED_SESSION_MARKER) return false;
    if (typeof user.sv === "number") {
      if (rawVersion !== null && user.sv < parseVersion(rawVersion)) return false;
    } else {
      const before = await redis.get(invalidBeforeKey(user.sub));
      if (before !== null && typeof user.iat === "number" && user.iat <= Number(before)) return false;
    }
    if (user.jti && (await redis.get(revokedTokenKey(user.jti)))) return false;
    return true;
  } catch (err) {
    if (process.env.NODE_ENV === "production") {
      console.error("[security] session store unreachable — rejecting parent token", err);
      return false;
    }
    return true;
  }
}

/**
 * Serialize push-token registration against the parent's durable `sessionVersion` boundary (`Parent` row
 * locked with `FOR NO KEY UPDATE`). Validation happens inside the transaction before `upsert`, so a stale
 * pre-revocation request never writes a transiently visible row, needs no wall-clock predicate, and a
 * current-session registration cannot be lost between a version bump and parent-wide cleanup.
 */
export async function registerParentPushToken(input: RegisterParentPushTokenInput) {
  const { user, token, platform, appVersion } = input;
  return withParentSessionLock(user.sub, async () =>
    prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT 1 FROM "Parent" WHERE "id" = ${user.sub} FOR NO KEY UPDATE`;
      const parent = await tx.parent.findUnique({
        where: { id: user.sub },
        select: { sessionVersion: true },
      });
      if (!parent) return null;
      const durableVersion = typeof parent.sessionVersion === "number" ? parent.sessionVersion : 0;
      if (!(await isSessionLiveForLockedParent(tx, user, durableVersion))) {
        return null;
      }
      return tx.parentPushToken.upsert({
        where: { token },
        update: { parentId: user.sub, platform, appVersion, sessionVersion: durableVersion, lastSeenAt: new Date() },
        create: { parentId: user.sub, token, platform, appVersion, sessionVersion: durableVersion },
      });
    }),
  );
}

/**
 * Is this parent token still live? Checks the parent's sessions version (or, for a pre-#117 token
 * without `sv`, the legacy invalid-before epoch) and then the per-token revocation. Fails open only
 * when the session store is unreachable outside production.
 *
 * The version is resolved **before** the `jti` is read (ADR-0032): on a cold Redis, resolving it is
 * what loads this parent's `RevokedToken` keys, so the `jti` check after it sees a single-logout
 * record that a restart had dropped. Same two round trips as before, in the order that is correct.
 */
export async function isParentSessionLive(user: ParentSessionClaims): Promise<boolean> {
  const redis = getRedis();
  try {
    if (user.sub) {
      if (typeof user.sv === "number") {
        if (user.sv < (await currentSessionVersion(user.sub))) return false;
      } else {
        // Legacy token: second-resolution `iat`, compared inclusively so a token minted in the
        // revocation second is dead as well (#117).
        const before = await redis.get(invalidBeforeKey(user.sub));
        if (before !== null && typeof user.iat === "number" && user.iat <= Number(before)) return false;
      }
    }
    if (user.jti && (await redis.get(revokedTokenKey(user.jti)))) return false;
    return true;
  } catch (err) {
    if (process.env.NODE_ENV === "production") {
      console.error("[security] session store unreachable — rejecting parent token", err);
      return false;
    }
    return true;
  }
}

/**
 * Revoke one access token by `jti`, durably (ADR-0032).
 *
 * Writes the `RevokedToken` row first and the Redis key second, in the same request: the row is the
 * record, the key is the cache `loadSessionState` rebuilds. Either write failing rejects — a logout
 * that reported success while the only copy of the revocation was lost is exactly the defect this
 * change removes.
 *
 * A failed `SET` leaves the row written and the key absent, which only matters while this parent's
 * marker still exists: an existing marker is never re-read, so the rebuild that would load the new
 * row would not run. So the marker is dropped before the error is rethrown, and the next request
 * reloads and finds the row. (Same reason as `invalidateSessionsBefore`: a node can refuse writes and
 * still accept `DEL`.) This key is not this token's key — it is the parent's, and the parent is where
 * that rebuild starts.
 *
 * `expiresAt` is the token's own end, not "now + something": the row must be prunable as soon as the
 * token it revokes could no longer be presented, and the key gets the same horizon so both halves of
 * one revocation expire together.
 */
export async function revokeTokenOnce(jti: string, parentId: string, ttlSeconds = REVOKED_TOKEN_TTL_SECONDS): Promise<void> {
  const expiresAt = new Date(Date.now() + ttlSeconds * 1000);
  await prisma.revokedToken.upsert({
    where: { jti },
    create: { jti, parentId, expiresAt },
    update: { expiresAt },
  });
  const redis = getRedis();
  try {
    await redis.set(revokedTokenKey(jti), "1", "EX", ttlSeconds);
  } catch (err) {
    if (parentId) await redis.del(sessionVersionKey(parentId)).catch(() => {});
    throw err;
  }
}

/**
 * Tombstone a deleted parent's sessions (#442): every token of theirs is refused from now on.
 *
 * Called after the `Parent` row is gone, so the marker never expires and needs no record behind it —
 * the row's absence is the record, and `loadSessionState` writes the same marker when a cold cache
 * finds no row. If the write fails, the marker is dropped instead (the same rule as
 * `invalidateSessionsBefore`): the next read then misses, finds no row and tombstones it itself. The
 * error is rethrown so the caller can say the deletion's cache step failed.
 */
export async function tombstoneParentSessions(parentId: string): Promise<void> {
  const redis = getRedis();
  try {
    await redis.set(sessionVersionKey(parentId), DELETED_SESSION_MARKER);
  } catch (err) {
    await redis.del(sessionVersionKey(parentId)).catch(() => {});
    throw err;
  }
}
