import type { FastifyError, FastifyInstance } from "fastify";
import { recordPoolTimeout } from "./stuckPool.js";

/**
 * Prisma codes that mean "the database was briefly out of reach or out of connections", not "the
 * request was wrong": P1001/P1002 can't reach / timed out, P1008 operation timed out, P1017 server closed
 * the connection, P2024 pool timeout, P2028 could not start a transaction in time. The 29 Nov 2026 load
 * test found P2028 on parent pause/resume under load answered as `400 invalid_input`, so the parent app
 * (#162 retries 5xx only) gave up and the ALB 5xx alarm never saw it.
 */
const TRANSIENT_PRISMA_CODES = new Set(["P1001", "P1002", "P1008", "P1017", "P2024", "P2028"]);

// Only operational categories. Never log an arbitrary driver code, target or message.
const LOGGABLE_DB_CODES = new Set([...TRANSIENT_PRISMA_CODES, "P2002", "P2003", "P2020", "P2025", "P2034"]);

function dbLogCode(error: { code?: unknown; errorCode?: unknown }): string {
  for (const value of [error.code, error.errorCode]) {
    if (typeof value === "string" && LOGGABLE_DB_CODES.has(value)) return value;
  }
  return "other";
}

export function isTransientDbError(error: unknown): boolean {
  const e = error as { code?: unknown; errorCode?: unknown; name?: unknown } | null;
  if (!e) return false;
  if (e.name === "PrismaClientInitializationError") return true;
  for (const c of [e.code, e.errorCode]) if (typeof c === "string" && TRANSIENT_PRISMA_CODES.has(c)) return true;
  return false;
}

/**
 * Codes that mean the connection itself is broken (server unreachable, connect timed out, server closed the
 * socket), so the pool may hold dead sockets, as after an RDS failover. One of these is enough to replace the pool.
 * P2024/P2028 (pool or transaction wait timed out) also happen on a healthy but busy database, where a second pool
 * would only add connections. They stay 503-and-retry unless many arrive while no query completes (`stuckPool.ts`).
 * The #1404 readiness check stays the backstop: it replaces the whole task.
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
  app.setErrorHandler<FastifyError>((error, req, reply) => {
    // Checked first: these are Prisma-shaped too, but a retry can succeed, so they must be a 5xx.
    if (isTransientDbError(error)) {
      req.log.error({ failure: "db_unavailable", dbCode: dbLogCode(error) }, "request failed");
      // A pool whose sockets died with the old primary does not heal by itself: put a new one in its place
      // (#1503). Imported lazily: test helpers import this file while mocking db.js, and a static import would cycle.
      const broken = isBrokenConnectionError(error);
      const stuck = !broken && isPoolTimeoutError(error) && recordPoolTimeout();
      if (broken || stuck) {
        const reason = broken ? "broken_connection" : "stuck_pool";
        // Not awaited: the 503 goes out at once; the replacement and its log lines follow.
        void import("../db.js")
          .then(async (db) => {
            const replacement = typeof db.replacePrismaPool === "function" ? db.replacePrismaPool() : null;
            if (!replacement) return; // already under way
            req.log.warn({ reason }, "Prisma connection pool: replacement started");
            const tries = await replacement;
            req.log.warn({ reason, tries }, "Prisma connection pool: replaced");
          })
          // A fixed word, not the error: a driver's message can name the host or carry parts of a query.
          .catch((err: { code?: unknown } | null) => {
            const failure = err?.code === "TOO_MANY_OPEN_CLIENTS" ? "too_many_open_clients" : "unexpected";
            req.log.error({ reason, failure }, "Prisma connection pool: replacement failed");
          });
      }
      return reply.code(503).send({ error: "temporarily_unavailable" });
    }
    const errStr = String(error?.message ?? "") + String(error?.stack ?? "");
    if (/prisma|invocation|P2020|P2002|P2003/i.test(errStr) || error.name === "PrismaClientKnownRequestError") {
      req.log.error({ failure: "db_invalid_input", dbCode: dbLogCode(error) }, "request failed");
      return reply.code(400).send({ error: "invalid_input" });
    }
    // Redis unreachable: ioredis gave up retrying, or the connection was refused. Answer 503 without the
    // driver's message. The fail-closed rate-limit buckets (auth, pairing claim) end here when they
    // cannot count (plan 2.7), and a client retries a 5xx (#162).
    if (error.name === "MaxRetriesPerRequestError" || (error as { code?: string }).code === "ECONNREFUSED") {
      req.log.error({ failure: "cache_unavailable" }, "request failed");
      return reply.code(503).send({ error: "temporarily_unavailable" });
    }
    // A scan or context failure can carry a sender in its text, metadata or driver code.
    // Keep Fastify's own parser statuses, but never serialize a thrown error from either route.
    const isScan = req.routeOptions.url === "/v1/social/scan";
    if (isScan || req.routeOptions.url === "/v1/social/context") {
      const status = error.statusCode;
      const httpStatus = typeof status === "number" && status >= 400 && status < 600 && Number.isInteger(status) ? status : 500;
      req.log.error({ failure: isScan ? "scan_failed" : "context_failed" }, "request failed");
      return reply.code(httpStatus).send({ error: httpStatus < 500 ? "invalid_input" : "internal_error" });
    }
    return reply.send(error);
  });
}
