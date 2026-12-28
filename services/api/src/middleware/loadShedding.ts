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
 * Not counted: the load balancer's two checks, `/health` and `/health/ready` (it must always reach them, or it
 * would replace a task that is merely busy), and the one WebSocket route, `GET /v1/ws` with an Upgrade header
 * (long-lived, not a request waiting on the pool). The exemptions are exact: `/health/deep` reads Postgres and
 * Redis, and an `Upgrade: websocket` header on any other route does not upgrade anything (Antigravity's R3
 * review of #1405: a header-only exemption let any client bypass the limit).
 *
 * A computer's question that waits for a command (#2354) is counted while it works and gives its place back when it
 * starts to wait: the route calls [leaveInFlight] after all its checks, so nothing in a request can ask for that.
 */
export const DEFAULT_MAX_IN_FLIGHT = 200;
export const RETRY_AFTER_SECONDS = 2;

const EXEMPT_PATHS = new Set(["/health", "/health/ready"]);
/** The only WebSocket route (`realtime/gateway.ts`). */
export const WEBSOCKET_PATH = "/v1/ws";
const COUNTED = Symbol("loadShedCounted");

const RELEASE = Symbol("loadShedRelease");

type CountedRequest = FastifyRequest & { [COUNTED]?: boolean; [RELEASE]?: () => void };

/** This request has done its work and only waits now (`lib/commandWait.ts`, which has its own limit). */
export function leaveInFlight(req: FastifyRequest): void {
  (req as CountedRequest)[RELEASE]?.();
}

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
    if (req.method === "GET" && EXEMPT_PATHS.has(path)) return;
    if (req.method === "GET" && path === WEBSOCKET_PATH && req.headers.upgrade?.toLowerCase() === "websocket") return;
    if (inFlight >= maxInFlight) {
      req.log.warn({ inFlight, maxInFlight }, "load shedding: answered 503 overloaded");
      return reply.code(503).header("Retry-After", String(RETRY_AFTER_SECONDS)).send({ error: "overloaded" });
    }
    inFlight += 1;
    req[COUNTED] = true;
    req[RELEASE] = () => release(req);
  });
  // onResponse runs once a reply is sent, on success and on error; onRequestAbort covers a client that
  // hangs up first. `release` is idempotent, so a request that sees both is released once.
  app.addHook("onResponse", async (req: CountedRequest) => release(req));
  app.addHook("onRequestAbort", async (req: CountedRequest) => release(req));

  return { inFlight: () => inFlight };
}
