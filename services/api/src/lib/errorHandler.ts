import type { FastifyInstance } from "fastify";
import { recordPoolTimeout } from "./stuckPool.js";

/**
 * Prisma codes that mean "the database was briefly out of reach or out of connections", not "the
 * request was wrong": P1001/P1002 can't reach / timed out, P1008 operation timed out, P1017 server closed
 * the connection, P2024 pool timeout, P2028 could not start a transaction in time. The 29 Nov 2026 load
 * test found P2028 on parent pause/resume under load answered as `400 invalid_input`, so the parent app
 * (#162 retries 5xx only) gave up and the ALB 5xx alarm never saw it.
 */
const TRANSIENT_PRISMA_CODES = new Set(["P1001", "P1002", "P1008", "P1017", "P2024", "P2028"]);

export function isTransientDbError(error: unknown): boolean {
  const e = error as { code?: unknown; errorCode?: unknown; name?: unknown } | null;
  if (!e) return false;
  if (e.name === "PrismaClientInitializationError") return true;
  for (const c of [e.code, e.errorCode]) if (typeof c === "string" && TRANSIENT_PRISMA_CODES.has(c)) return true;
  return false;
}

/**
 * Codes that mean the connection itself is broken (server unreachable, connect timed out, server closed the
 * socket), so the pool may hold dead sockets, as after an RDS failover. Only these reset the shared pool.
 * P2024/P2028 (pool or transaction wait timed out) also happen on a healthy but busy database; resetting
 * then would abort other requests' valid transactions (Codex's healthy-pool control on #1327), so on their own
 * they stay 503-and-retry. #1503: a pool stuck on P2024 after a failover is reset by the stuck-pool detector
 * (many timeouts and no query completing, see stuckPool.ts); the #1404 readiness check stays the backstop.
 */
const BROKEN_CONNECTION_CODES = new Set(["P1001", "P1002", "P1017"]);

/**
 * #1509 (Codex review): only a pool wait (P2024) or a transaction-start wait (P2028) counts toward the stuck-pool
 * detector. P1008 (an operation timed out) is a slow query, not a pool holding dead sockets, so it stays
 * 503-and-retry without counting.
 */
const POOL_TIMEOUT_CODES = new Set(["P2024", "P2028"]);

export function isPoolTimeoutError(error: unknown): boolean {
  const e = error as { code?: unknown; errorCode?: unknown } | null;
  if (!e) return false;
  for (const c of [e.code, e.errorCode]) if (typeof c === "string" && POOL_TIMEOUT_CODES.has(c)) return true;
  return false;
}

export function isBrokenConnectionError(error: unknown): boolean {
  const e = error as { code?: unknown; errorCode?: unknown; name?: unknown } | null;
  if (!e) return false;
  if (e.name === "PrismaClientInitializationError") return true;
  for (const c of [e.code, e.errorCode]) if (typeof c === "string" && BROKEN_CONNECTION_CODES.has(c)) return true;
  return false;
}

/**
 * Global error handler: sanitize database / Prisma internal errors to avoid leaking stack traces or
 * schema internals.
 *
 * #167: a route must never depend on this mapping for a status that is part of a contract. It turns
 * anything Prisma-shaped into `400 invalid_input`, and a client following #162 retries a 5xx, not a
 * 400 — so a post-consume failure replies 503 `reset_unavailable` explicitly instead of rethrowing.
 *
 * Exported so tests can install the production handler (`test/helpers.ts` `buildApp`). It lives here
 * rather than in `server.ts` because importing `server.ts` boots Redis, Prisma and the listener.
 */
export function registerErrorHandler(app: FastifyInstance): void {
  app.setErrorHandler((error, req, reply) => {
    // Checked first: these are Prisma-shaped too, but a retry can succeed, so they must be a 5xx.
    if (isTransientDbError(error)) {
      req.log.error(error);
      // A pool stuck on dead sockets (e.g. after a database failover) never heals by itself: drop it, but only
      // when the connection is known broken (see BROKEN_CONNECTION_CODES).
      // Imported lazily: test helpers import this file while mocking db.js, and a static import would cycle.
      const broken = isBrokenConnectionError(error);
      const stuck = !broken && isPoolTimeoutError(error) && recordPoolTimeout();
      if (broken || stuck) {
        const reason = broken ? "broken_connection" : "stuck_pool";
        // Not awaited: the 503 goes out at once; the reset and its log line follow.
        void import("../db.js")
          .then((db) => (typeof db.resetPrismaPool === "function" ? db.resetPrismaPool() : undefined))
          .then((result) => {
            // #1503: the 3 Dec run showed 0 reset log lines; #1509 review: a rejected disconnect must log as a
            // failure, never as a reset.
            if (result === "reset") req.log.warn({ reason }, "transient database error: Prisma connection pool reset");
            else if (result === "failed") req.log.error({ reason }, "Prisma connection pool reset failed");
          })
          .catch((resetError) => req.log.error({ err: resetError, reason }, "Prisma connection pool reset failed"));
      }
      return reply.code(503).send({ error: "temporarily_unavailable" });
    }
    const errStr = String(error?.message ?? "") + String(error?.stack ?? "");
    if (/prisma|invocation|P2020|P2002|P2003/i.test(errStr) || error.name === "PrismaClientKnownRequestError") {
      req.log.error(error);
      return reply.code(400).send({ error: "invalid_input" });
    }
    // Redis unreachable: ioredis gave up retrying, or the connection was refused. Answer 503 without the
    // driver's message. The fail-closed rate-limit buckets (auth, pairing claim) end here when they
    // cannot count (plan 2.7), and a client retries a 5xx (#162).
    if (error.name === "MaxRetriesPerRequestError" || (error as { code?: string }).code === "ECONNREFUSED") {
      req.log.error(error);
      return reply.code(503).send({ error: "temporarily_unavailable" });
    }
    return reply.send(error);
  });
}
