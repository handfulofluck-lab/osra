import type { FastifyInstance } from "fastify";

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
      // A pool stuck on dead sockets (e.g. after a database failover) never heals by itself: drop it.
      // Imported lazily: test helpers import this file while mocking db.js, and a static import would cycle.
      void import("../db.js")
        .then((db) => {
          if (typeof db.resetPrismaPool === "function" && db.resetPrismaPool()) {
            req.log.warn("transient database error: Prisma connection pool reset");
          }
        })
        .catch(() => undefined);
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
