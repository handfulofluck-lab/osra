import { Writable } from "node:stream";
import Fastify, { LogController } from "fastify";
import { describe, expect, it } from "vitest";
import {
  DEFAULT_DEVICE_OK_SAMPLE,
  REDACT_PATHS,
  ROUTINE_DEVICE_ROUTES,
  registerRequestLog,
  sampleRateFromEnv,
  shouldLogRequest,
} from "../src/lib/requestLog.js";
import { LOGGER_SERIALIZERS } from "../src/lib/logRedaction.js";

// #1397: one line per request, routine device check-ins sampled, never family data or credentials.

function capture() {
  const lines: Record<string, unknown>[] = [];
  const stream = new Writable({
    write(chunk, _enc, cb) {
      for (const l of chunk.toString().split("\n")) if (l.trim()) lines.push(JSON.parse(l));
      cb();
    },
  });
  return { lines, stream };
}

async function buildApp(sampleRate: number) {
  const { lines, stream } = capture();
  const app = Fastify({
    logger: { level: "info", stream, serializers: LOGGER_SERIALIZERS, redact: { paths: REDACT_PATHS, censor: "[redacted]" } },
    logController: new LogController({ disableRequestLogging: true }),
  });
  registerRequestLog(app, sampleRate);
  app.get("/v1/devices/:id/commands", async () => ({ commands: [] }));
  app.post("/v1/location/ping", async (req) => {
    // A handler that wrongly logs a whole body must not leak it.
    req.log.info({ body: req.body, fix: { lat: 25.2, lng: 55.3 }, token: "abc", email: "p@example.com" }, "debug");
    return { ok: true };
  });
  app.post("/v1/controls/children/:id/pause", async () => ({ ok: true }));
  app.get("/v1/devices/:id/fail", async (_req, reply) => reply.code(500).send({ error: "x" }));
  await app.ready();
  return { app, lines };
}

const completed = (lines: Record<string, unknown>[]) => lines.filter((l) => l.msg === "request completed");

describe("shouldLogRequest", () => {
  it("keeps errors, slow calls and non-routine routes; samples routine device OK calls", () => {
    const never = () => 0.99;
    expect(shouldLogRequest({ method: "GET", route: "/v1/devices/:id/commands", statusCode: 200, durationMs: 20 }, 0.05, never)).toBe(false);
    expect(shouldLogRequest({ method: "GET", route: "/v1/devices/:id/commands", statusCode: 200, durationMs: 20 }, 0.05, () => 0.01)).toBe(true);
    expect(shouldLogRequest({ method: "GET", route: "/v1/devices/:id/commands", statusCode: 401, durationMs: 20 }, 0, never)).toBe(true);
    expect(shouldLogRequest({ method: "GET", route: "/v1/devices/:id/commands", statusCode: 200, durationMs: 1500 }, 0, never)).toBe(true);
    expect(shouldLogRequest({ method: "POST", route: "/v1/controls/children/:id/pause", statusCode: 200, durationMs: 20 }, 0, never)).toBe(true);
    expect(shouldLogRequest({ method: "POST", route: "/v1/devices/:id/commands/:commandId/ack", statusCode: 200, durationMs: 20 }, 0, never)).toBe(true);
    expect(shouldLogRequest({ method: "GET", route: undefined, statusCode: 404, durationMs: 1 }, 0, never)).toBe(true);
  });

  it("reads the sample rate from LOG_SAMPLE_DEVICE_OK, clamped, default 1 in 20", () => {
    expect(sampleRateFromEnv({})).toBe(DEFAULT_DEVICE_OK_SAMPLE);
    expect(sampleRateFromEnv({ LOG_SAMPLE_DEVICE_OK: "1" })).toBe(1);
    expect(sampleRateFromEnv({ LOG_SAMPLE_DEVICE_OK: "7" })).toBe(1);
    expect(sampleRateFromEnv({ LOG_SAMPLE_DEVICE_OK: "-1" })).toBe(0);
    expect(sampleRateFromEnv({ LOG_SAMPLE_DEVICE_OK: "nope" })).toBe(DEFAULT_DEVICE_OK_SAMPLE);
  });

  it("lists only device check-in routes, never a parent action or sign-in", () => {
    for (const r of ROUTINE_DEVICE_ROUTES) {
      expect(r).not.toMatch(/auth|pair|controls|\/ack|account|billing/);
    }
  });
});

describe("request log hook", () => {
  it("writes exactly one line per kept request and none for a dropped routine check-in", async () => {
    const { app, lines } = await buildApp(0);
    await app.inject({ method: "GET", url: "/v1/devices/d1/commands" });
    await app.inject({ method: "POST", url: "/v1/controls/children/c1/pause" });
    await app.inject({ method: "GET", url: "/v1/devices/d1/fail" });
    const done = completed(lines);
    expect(done.map((l) => l.route)).toEqual(["/v1/controls/children/:id/pause", "/v1/devices/:id/fail"]);
    expect(lines.some((l) => l.msg === "incoming request")).toBe(false);
    expect(done[1].statusCode).toBe(500);
    expect(done[1].level).toBe(50);
    await app.close();
  });

  it("keeps every routine check-in when the rate is 1 (staging)", async () => {
    const { app, lines } = await buildApp(1);
    for (let i = 0; i < 5; i++) await app.inject({ method: "GET", url: "/v1/devices/d1/commands" });
    expect(completed(lines)).toHaveLength(5);
    expect(completed(lines)[0].sampled).toBe(true);
    await app.close();
  });

  it("never lets a location, message, name, email or token reach a log line", async () => {
    const { app, lines } = await buildApp(1);
    await app.inject({
      method: "POST",
      url: "/v1/location/ping?token=secret-token",
      headers: { authorization: "Bearer very-secret" },
      payload: { lat: 25.2, lng: 55.3, text: "hello from my child", name: "Sara" },
    });
    const all = JSON.stringify(lines);
    for (const leaked of ["25.2", "55.3", "hello from my child", "Sara", "very-secret", "secret-token", "p@example.com", "\"abc\""]) {
      expect(all).not.toContain(leaked);
    }
    expect(all).toContain("[redacted]");
    await app.close();
  });
});
