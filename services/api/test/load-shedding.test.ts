import Fastify from "fastify";
import { describe, expect, it } from "vitest";
import { DEFAULT_MAX_IN_FLIGHT, RETRY_AFTER_SECONDS, WEBSOCKET_PATH, maxInFlightFromEnv, registerLoadShedding } from "../src/middleware/loadShedding.js";

/** A route that stays in flight until the test lets it go, so the in-flight count is under test control. */
function appWithGate(maxInFlight: number) {
  const app = Fastify({ logger: false });
  const shed = registerLoadShedding(app, maxInFlight);
  const waiting: Array<() => void> = [];
  const releaseAll = () => waiting.splice(0).forEach((go) => go());
  app.get("/slow", () => new Promise<{ ok: true }>((resolve) => waiting.push(() => resolve({ ok: true }))));
  app.get("/fast", async () => ({ ok: true }));
  app.get("/health", async () => ({ ok: true }));
  app.get("/health/ready", async () => ({ ok: true }));
  app.get("/health/deep", async () => ({ ok: true }));
  app.get(WEBSOCKET_PATH, async () => ({ ok: true }));
  app.post("/fast", async () => ({ ok: true }));
  app.get("/boom", async () => {
    throw new Error("handler failed");
  });
  return { app, shed, waiting, releaseAll };
}

const tick = () => new Promise((r) => setTimeout(r, 5));

describe("load shedding (1 Dec 2026 load test: answer 503 fast instead of queueing to the ALB timeout)", () => {
  it("admits requests up to the limit and answers 503 overloaded with Retry-After past it", async () => {
    const { app, shed, waiting, releaseAll } = appWithGate(2);
    const a = app.inject({ method: "GET", url: "/slow" });
    const b = app.inject({ method: "GET", url: "/slow" });
    while (waiting.length < 2) await tick();
    expect(shed.inFlight()).toBe(2);

    const refused = await app.inject({ method: "GET", url: "/fast" });
    expect(refused.statusCode).toBe(503);
    expect(refused.headers["retry-after"]).toBe(String(RETRY_AFTER_SECONDS));
    expect(refused.json()).toEqual({ error: "overloaded" });

    releaseAll();
    expect((await a).statusCode).toBe(200);
    expect((await b).statusCode).toBe(200);
    expect(shed.inFlight()).toBe(0);
    expect((await app.inject({ method: "GET", url: "/fast" })).statusCode).toBe(200);
    await app.close();
  });

  it("never sheds the health checks, so a busy task is not replaced by the load balancer", async () => {
    const { app, waiting, releaseAll } = appWithGate(1);
    const a = app.inject({ method: "GET", url: "/slow" });
    while (waiting.length < 1) await tick();
    expect((await app.inject({ method: "GET", url: "/health" })).statusCode).toBe(200);
    expect((await app.inject({ method: "GET", url: "/health/ready" })).statusCode).toBe(200);
    releaseAll();
    await a;
    await app.close();
  });

  it("sheds /health/deep: only the load balancer's two checks are exempt", async () => {
    const { app, waiting, releaseAll } = appWithGate(1);
    const a = app.inject({ method: "GET", url: "/slow" });
    while (waiting.length < 1) await tick();
    expect((await app.inject({ method: "GET", url: "/health/deep" })).statusCode).toBe(503);
    releaseAll();
    await a;
    await app.close();
  });

  it("exempts only the real WebSocket route with an Upgrade header", async () => {
    const { app, waiting, releaseAll } = appWithGate(1);
    const a = app.inject({ method: "GET", url: "/slow" });
    while (waiting.length < 1) await tick();
    const upgrade = { upgrade: "websocket", connection: "Upgrade" };
    expect((await app.inject({ method: "GET", url: WEBSOCKET_PATH, headers: upgrade })).statusCode).not.toBe(503);
    releaseAll();
    await a;
    await app.close();
  });

  it("still sheds ordinary routes that send a spoofed Upgrade: websocket header (R3 review of #1405)", async () => {
    const { app, waiting, releaseAll } = appWithGate(1);
    const a = app.inject({ method: "GET", url: "/slow" });
    while (waiting.length < 1) await tick();
    const upgrade = { upgrade: "websocket", connection: "Upgrade" };
    for (const method of ["GET", "POST"] as const) {
      const res = await app.inject({ method, url: "/fast", headers: upgrade });
      expect(res.statusCode).toBe(503);
      expect(res.headers["retry-after"]).toBe(String(RETRY_AFTER_SECONDS));
    }
    expect((await app.inject({ method: "GET", url: WEBSOCKET_PATH })).statusCode).toBe(503); // no Upgrade header
    releaseAll();
    await a;
    await app.close();
  });

  it("releases the slot when a handler throws, so errors do not leak capacity", async () => {
    const { app, shed } = appWithGate(1);
    for (let i = 0; i < 5; i++) expect((await app.inject({ method: "GET", url: "/boom" })).statusCode).toBe(500);
    expect(shed.inFlight()).toBe(0);
    expect((await app.inject({ method: "GET", url: "/fast" })).statusCode).toBe(200);
    await app.close();
  });

  it("a limit of 0 turns shedding off", async () => {
    const { app, waiting, releaseAll } = appWithGate(0);
    const pending = [1, 2, 3].map(() => app.inject({ method: "GET", url: "/slow" }));
    while (waiting.length < 3) await tick();
    expect((await app.inject({ method: "GET", url: "/fast" })).statusCode).toBe(200);
    releaseAll();
    await Promise.all(pending);
    await app.close();
  });

  it("reads LOAD_SHED_MAX_IN_FLIGHT, falling back to the default on a bad value", () => {
    expect(maxInFlightFromEnv(undefined)).toBe(DEFAULT_MAX_IN_FLIGHT);
    expect(maxInFlightFromEnv("")).toBe(DEFAULT_MAX_IN_FLIGHT);
    expect(maxInFlightFromEnv("350")).toBe(350);
    expect(maxInFlightFromEnv("0")).toBe(0);
    expect(maxInFlightFromEnv("-4")).toBe(DEFAULT_MAX_IN_FLIGHT);
    expect(maxInFlightFromEnv("lots")).toBe(DEFAULT_MAX_IN_FLIGHT);
  });
});
