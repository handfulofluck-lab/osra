import Fastify from "fastify";
import fastifyJwt from "@fastify/jwt";
import type { Redis } from "ioredis";
import { describe, expect, it } from "vitest";
import { AUTH_RATE_LIMIT, GLOBAL_RATE_LIMIT, PAIR_CLAIM_RATE_LIMIT, globalRateLimitKey, registerRateLimits, trustProxyFromEnv } from "../src/lib/rateLimits.js";
import { FakeRateLimitRedis } from "./helpers.js";

// #1398: phones behind one carrier/school address get a bucket per device, not one shared bucket.

const SECRET = "test-secret-1398";

async function buildApp() {
  const app = Fastify({ logger: false, trustProxy: trustProxyFromEnv("1") });
  await app.register(fastifyJwt, { secret: SECRET });
  await registerRateLimits(app, new FakeRateLimitRedis() as unknown as Redis);
  app.get("/open", async () => ({ ok: true }));
  app.post("/login", { config: { rateLimit: AUTH_RATE_LIMIT } }, async () => ({ ok: true }));
  app.post("/claim", { config: { rateLimit: PAIR_CLAIM_RATE_LIMIT } }, async () => ({ ok: true }));
  await app.ready();
  return app;
}

describe("globalRateLimitKey", () => {
  const verify = (t: string) => {
    if (t === "good-device") return { role: "device", deviceId: "d1" };
    if (t === "good-parent") return { role: "parent", sub: "p1" };
    throw new Error("bad signature");
  };
  const req = (auth?: string) => ({ headers: auth ? { authorization: auth } : {}, ip: "203.0.113.9" });

  it("keys a verified device token on its device", () => {
    expect(globalRateLimitKey(req("Bearer good-device"), verify)).toBe("dev:d1");
  });
  it("keeps parents, missing and forged tokens on the address", () => {
    expect(globalRateLimitKey(req("Bearer good-parent"), verify)).toBe("203.0.113.9");
    expect(globalRateLimitKey(req(), verify)).toBe("203.0.113.9");
    expect(globalRateLimitKey(req("Bearer forged"), verify)).toBe("203.0.113.9");
    expect(globalRateLimitKey(req("Basic x"), verify)).toBe("203.0.113.9");
  });
});

describe("global bucket with device tokens", () => {
  it("two devices behind one address each get the full limit; a forged token does not", async () => {
    const app = await buildApp();
    const tok = (deviceId: string) => app.jwt.sign({ sub: deviceId, deviceId, role: "device" });
    const call = (auth: string) =>
      app.inject({ method: "GET", url: "/open", headers: { "x-forwarded-for": "198.51.100.1", authorization: auth } });

    for (let i = 0; i < GLOBAL_RATE_LIMIT.max; i++) expect((await call(`Bearer ${tok("d1")}`)).statusCode).toBe(200);
    expect((await call(`Bearer ${tok("d1")}`)).statusCode).toBe(429);
    // Same address, other device: its own bucket.
    expect((await call(`Bearer ${tok("d2")}`)).statusCode).toBe(200);

    // Forged tokens share the address bucket, so rotating them buys nothing.
    for (let i = 0; i < GLOBAL_RATE_LIMIT.max; i++) await call(`Bearer forged-${i}`);
    expect((await call("Bearer forged-x")).statusCode).toBe(429);
    await app.close();
  });
});

describe("guessing brakes stay per address (#1398 R3)", () => {
  it.each([
    ["/login", AUTH_RATE_LIMIT.max],
    ["/claim", PAIR_CLAIM_RATE_LIMIT.max],
  ])("%s: a device token does not escape a blocked address", async (url, max) => {
    const app = await buildApp();
    const tok = (deviceId: string) => app.jwt.sign({ sub: deviceId, deviceId, role: "device" });
    const call = (auth?: string) =>
      app.inject({
        method: "POST",
        url,
        headers: { "x-forwarded-for": "198.51.100.7", ...(auth ? { authorization: auth } : {}) },
      });

    for (let i = 0; i < max; i++) expect((await call()).statusCode).toBe(200);
    expect((await call()).statusCode).toBe(429);
    expect((await call(`Bearer ${tok("d1")}`)).statusCode).toBe(429);
    expect((await call(`Bearer ${tok("d2")}`)).statusCode).toBe(429);
    await app.close();
  });
});
