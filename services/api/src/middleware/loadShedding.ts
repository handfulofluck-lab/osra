import type { FastifyInstance, FastifyRequest } from "fastify";

/**
 * Fast load shedding: past a per-task limit of requests in flight, answer `503 overloaded` with
 * `Retry-After` at once instead of queueing.
 *
 * Why (1 Dec 2026 load test, 50,000 families): at saturation the API kept accepting work, every request
 * queued behind a full Prisma pool, and phones waited up to the load balancer's 60 s timeout (p95 59 s,
 * 14,931 ELB 5xx). A phone that waits 60 s and then retries doubles the load. A quick 503 with
 * `Retry-After` keeps the requests that are admitted fast, and both apps already treat a 5xx as
 * retryable (#162 parent app; the child agent's pollers back off on a 5xx).
 *
 * The limit counts requests per task, so the fleet's limit grows with autoscaling. At the healthy
 * 10,000-family load each task had about 20 requests in flight (≈70 req/s × 0.3 s); the default of 200
 * is ten times that, so only real overload trips it. `LOAD_SHED_MAX_IN_FLIGHT=0` turns shedding off.
 *
 * Not counted: the health checks (the load balancer must always reach them, or it would replace a task
 * that is merely busy) and WebSocket upgrades (long-lived, they are not requests waiting on the pool).
 */
export const DEFAULT_MAX_IN_FLIGHT = 200;
export const RETRY_AFTER_SECONDS = 2;

const EXEMPT = /^\/health(\/|$)/;
const COUNTED = Symbol("loadShedCounted");

type CountedRequest = FastifyRequest & { [COUNTED]?: boolean };

export function maxInFlightFromEnv(raw: string | undefined): number {
  if (raw === undefined || raw.trim() === "") return DEFAULT_MAX_IN_FLIGHT;
  const n = Number(raw);
  return Number.isInteger(n) && n >= 0 ? n : DEFAULT_MAX_IN_FLIGHT;
}

export function registerLoadShedding(app: FastifyInstance, maxInFlight = maxInFlightFromEnv(process.env.LOAD_SHED_MAX_IN_FLIGHT)): { inFlight: () => number } {
  let inFlight = 0;
  if (maxInFlight <= 0) return { inFlight: () => inFlight };

  const release = (req: CountedRequest) => {
    if (req[COUNTED]) {
      req[COUNTED] = false;
      inFlight -= 1;
    }
  };

  app.addHook("onRequest", async (req: CountedRequest, reply) => {
    const path = req.url.split("?", 1)[0];
    if (EXEMPT.test(path) || req.headers.upgrade?.toLowerCase() === "websocket") return;
    if (inFlight >= maxInFlight) {
      req.log.warn({ inFlight, maxInFlight }, "load shedding: answered 503 overloaded");
      return reply.code(503).header("Retry-After", String(RETRY_AFTER_SECONDS)).send({ error: "overloaded" });
    }
    inFlight += 1;
    req[COUNTED] = true;
  });
  // onResponse runs once a reply is sent, on success and on error; onRequestAbort covers a client that
  // hangs up first. `release` is idempotent, so a request that sees both is released once.
  app.addHook("onResponse", async (req: CountedRequest) => release(req));
  app.addHook("onRequestAbort", async (req: CountedRequest) => release(req));

  return { inFlight: () => inFlight };
}
