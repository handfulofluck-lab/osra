import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { hasOneTimePath, redactUrl } from "./logRedaction.js";

/**
 * One log line per request, with routine device check-ins sampled (#1397).
 *
 * Fastify's default request logging writes two lines per request ("incoming request" and "request
 * completed"), and about 90% of our traffic is child phones checking in. CloudWatch bills logs per GB,
 * so the load test (#1281) priced logging above the servers. This hook replaces the default with a
 * single completion line and keeps every line that matters:
 *
 * - every error (status >= 400) and every slow request (>= SLOW_REQUEST_MS),
 * - every parent action, sign-in, pairing and command acknowledgement (anything not listed below),
 * - a sample (`LOG_SAMPLE_DEVICE_OK`, default 0.05 = 1 in 20) of successful routine device check-ins.
 *
 * The line carries only method, route, redacted URL (the route again where the path holds a one-time value), status, duration and request id: never a body,
 * a header, a location, a message, a name or a token (`REDACT_PATHS` below guards anything a handler
 * logs itself). Retention is set in Terraform (90 days in production, `base/logs.tf`).
 */

export const SLOW_REQUEST_MS = 1000;
export const DEFAULT_DEVICE_OK_SAMPLE = 0.05;

const WAITED = Symbol("waitedMs");

/** The time a question waited for a command (#2354) is no slowness: it gets its own field. */
export function noteWaited(req: FastifyRequest, ms: number): void {
  (req as FastifyRequest & { [WAITED]?: number })[WAITED] = Math.round(ms);
}

/** Routine device check-ins: route patterns as Fastify registers them (prefix included). */
export const ROUTINE_DEVICE_ROUTES: ReadonlySet<string> = new Set([
  "GET /v1/devices/:id/commands",
  "POST /v1/devices/:id/telemetry",
  "POST /v1/devices/:id/activity",
  "POST /v2/devices/:id/activity",
  "POST /v1/devices/:id/apps",
  "POST /v1/location/ping",
  "POST /v1/social/scan",
  "POST /v1/social/context",
  "POST /v1/social/preview-permission",
  "POST /v1/content/search-event",
  "POST /v1/content/youtube-watch",
  "GET /v1/rules/:childId",
  "GET /v1/blocklists",
  "GET /v1/blocklists/",
]);

/**
 * Field paths pino replaces with "[redacted]" if a handler ever logs them. Keeps family data and
 * credentials out of log aggregation even when someone logs a whole object by mistake.
 */
export const REDACT_PATHS = [
  "req.headers.authorization",
  "req.headers.cookie",
  "req.headers['x-familyshield-signature']",
  "req.body",
  "res.headers['set-cookie']",
  ...["password", "token", "accessToken", "refreshToken", "ticket", "deviceKey", "secret", "otp", "verificationCode",
    "email", "phone", "name", "firstName", "lastName", "displayName",
    "lat", "lng", "lon", "latitude", "longitude", "accuracy", "address",
    "contact", "text", "body", "content", "snippet", "messageText", "messages", "title"]
    .flatMap((k) => [k, `*.${k}`]),
  // #1108 (Ahmed's R3, condition 1): the reset route's body carries a PIN, a password and an authenticator
  // code, and its command row carries the PIN's hash. `*.body` above already covers an error that holds the
  // request body; these cover the fields themselves and a command row or message.
  ...["pin", "newPin", "mfaCode", "pinHash", "payload.pinHash"].flatMap((k) => [k, `*.${k}`]),
];

export function sampleRateFromEnv(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.LOG_SAMPLE_DEVICE_OK;
  if (raw === undefined || raw.trim() === "") return DEFAULT_DEVICE_OK_SAMPLE;
  const n = Number(raw);
  if (!Number.isFinite(n)) return DEFAULT_DEVICE_OK_SAMPLE;
  return Math.min(1, Math.max(0, n));
}

export type RequestLogInput = {
  method: string;
  route: string | undefined;
  statusCode: number;
  durationMs: number;
};

/** Pure decision, so a test can pin it: true = write the line. */
export function shouldLogRequest(input: RequestLogInput, sampleRate: number, random: () => number = Math.random): boolean {
  if (input.statusCode >= 400) return true;
  if (input.durationMs >= SLOW_REQUEST_MS) return true;
  if (!input.route || !ROUTINE_DEVICE_ROUTES.has(`${input.method.toUpperCase()} ${input.route}`)) return true;
  return random() < sampleRate;
}

function routeOf(req: FastifyRequest): string | undefined {
  // Fastify 4.27+: routeOptions.url is the registered pattern (":id", not the real id).
  return (req as unknown as { routeOptions?: { url?: string } }).routeOptions?.url;
}

/** Use with `Fastify({ logController: new LogController({ disableRequestLogging: true }), ... })`. */
export function registerRequestLog(app: FastifyInstance, sampleRate: number = sampleRateFromEnv()): void {
  app.addHook("onResponse", async (req: FastifyRequest, reply: FastifyReply) => {
    try {
      const route = routeOf(req);
      const waitedMs = (req as FastifyRequest & { [WAITED]?: number })[WAITED];
      const durationMs = Math.max(0, Math.round(reply.elapsedTime ?? 0) - (waitedMs ?? 0));
      const statusCode = reply.statusCode;
      if (!shouldLogRequest({ method: req.method, route, statusCode, durationMs }, sampleRate)) return;
      const line = {
        method: req.method,
        route: route ?? null,
        url: route !== undefined && hasOneTimePath(route) ? route : redactUrl(req.url),
        statusCode,
        durationMs,
        ...(waitedMs === undefined ? {} : { waitedMs }),
        sampled: route !== undefined && ROUTINE_DEVICE_ROUTES.has(`${req.method.toUpperCase()} ${route}`) && statusCode < 400 && durationMs < SLOW_REQUEST_MS,
      };
      if (statusCode >= 500) req.log.error(line, "request completed");
      else if (statusCode >= 400) req.log.warn(line, "request completed");
      else req.log.info(line, "request completed");
    } catch {
      // Logging must never fail a request.
    }
  });
}
