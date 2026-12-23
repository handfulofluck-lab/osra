import { Writable } from "node:stream";
import fastifyJwt from "@fastify/jwt";
import Fastify, { type FastifyInstance } from "fastify";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { parseCapabilities, setupFor, UNKNOWN_NAMES_MAX } from "../src/lib/capabilities.js";
import { PAIR_SCRIPTS } from "../src/lib/pairApproval.js";
import { getRedis } from "../src/redis.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { MockRedis, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * ADR-0080, Ahmed's five conditions.
 *
 * Mutants: store the raw report in the claim -> "is stored nowhere" fails for pairing. Skip the value check -> the bad
 * value rows fail. Count each field on its own -> the 6 + 5 row fails. Log the names -> the log rows fail.
 */
const NAME = "telepathy_xq";

function report(grants: Record<string, unknown> = {}, features: Record<string, unknown> = {}) {
  return {
    client: { app: "child-android", version: "0.2.0", build: 2, flavour: "full" },
    grants: { accessibility: "granted", overlay: "missing", ...grants },
    features: { lock_screen: "ready", ...features },
  };
}
const many = (n: number, value: string) => Object.fromEntries(Array.from({ length: n }, (_, i) => [`${NAME}_${i}`, value]));

describe("ADR-0080: the check itself", () => {
  it("removes an unknown name and changes nothing else", () => {
    const plain = parseCapabilities(report(), "android");
    const extra = parseCapabilities(report({ [NAME]: "granted" }, { [NAME]: "ready" }), "android");
    expect(extra).toEqual({ ...plain, unknownNames: 2 });
    expect(plain).toMatchObject({ ok: true, unknownNames: 0 });
  });

  it("refuses an unknown name with a value that is not allowed, without repeating the name", () => {
    for (const bad of [report({ [NAME]: "banana" }), report({ [NAME]: { a: 1 } }), report({}, { [NAME]: "granted" })]) {
      const parsed = parseCapabilities(bad, "android");
      expect(parsed.ok).toBe(false);
      expect(JSON.stringify(parsed)).not.toContain(NAME);
    }
  });

  it("ignores 10 unknown names and refuses 11, counted over both fields", () => {
    expect(UNKNOWN_NAMES_MAX).toBe(10);
    expect(parseCapabilities(report(many(10, "granted")), "android").ok).toBe(true);
    expect(parseCapabilities(report(many(11, "granted")), "android").ok).toBe(false);
    expect(parseCapabilities(report(many(6, "granted"), many(5, "ready")), "android").ok).toBe(false);
  });

  it("never makes a missing known name granted or working", () => {
    const parsed = parseCapabilities(report({ [NAME]: "granted", constructor: "granted" }, { [NAME]: "ready" }), "android");
    if (!parsed.ok) throw new Error(parsed.issue);
    expect(parsed.value.grants).toEqual({ accessibility: "granted", overlay: "missing" });
    expect(parsed.value.features).toEqual({ lock_screen: "ready" });
    const now = new Date();
    expect(setupFor({ capabilities: parsed.value, capabilitiesReportedAt: now })).toEqual(
      setupFor({ capabilities: report(), capabilitiesReportedAt: now }),
    );
  });

  it("handles a __proto__ name like any other unknown name", () => {
    const raw = JSON.parse(JSON.stringify(report()).replace('"accessibility"', '"__proto__":"granted","accessibility"'));
    const parsed = parseCapabilities(raw, "android");
    expect(parsed).toMatchObject({ ok: true, unknownNames: 1 });
  });

  it("stays strict everywhere else", () => {
    expect(parseCapabilities({ ...report(), [NAME]: "granted" }, "android").ok).toBe(false);
    expect(parseCapabilities(report({ accessibility: "banana" }), "android").ok).toBe(false);
    expect(parseCapabilities(report({ [`x${"y".repeat(5000)}`]: "granted" }), "android").ok).toBe(false);
  });
});

describe("ADR-0080: both routes", () => {
  const store = new Map<string, string>();
  let lines: string[];
  let app: FastifyInstance;

  beforeEach(async () => {
    resetPrismaMock();
    store.clear();
    lines = [];
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (key: string) => store.get(key) ?? null);
    redis.set.mockImplementation(async (key: string, value: unknown) => {
      store.set(key, String(value));
      return "OK";
    });
    redis.eval.mockImplementation(async (script: string, _n: number, ...args: string[]) => {
      if (script !== PAIR_SCRIPTS.reserve) throw new Error(`unexpected script: ${script}`);
      const value = store.get(args[0]!);
      if (value === undefined) return [0];
      store.set(args[1]!, args[2]!);
      return [1, value, 600_000];
    });
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", platform: "android", child: { familyId: "fam-1" } });
    prismaMock.device.update.mockResolvedValue({ id: "dev-1" });
    const stream = new Writable({ write(chunk, _enc, done) { lines.push(String(chunk)); done(); } });
    app = Fastify({ logger: { level: "trace", stream } });
    await app.register(fastifyJwt, { secret: "test-secret" });
    await app.register(deviceRoutes, { prefix: "/v1/devices" });
    await app.ready();
  });

  const telemetry = (capabilities: unknown) =>
    app.inject({ method: "POST", url: "/v1/devices/dev-1/telemetry", headers: deviceHeader(app), payload: { batteryPct: 42, capabilities } });
  const claim = (capabilities: unknown) => {
    store.set("pair:246813", JSON.stringify({ childId: "child-1", familyId: "fam-1" }));
    return app.inject({
      method: "POST",
      url: "/v1/devices/pair/claim",
      payload: { code: "246813", platform: "android", model: "Test", osVersion: "14", capabilities },
    });
  };
  /** Everything the mocked database and Redis were given, and every log line. */
  const written = () => JSON.stringify([Object.values(prismaMock).flatMap((model) =>
    Object.values((model ?? {}) as Record<string, unknown>).map((fn) => (fn as { mock?: { calls: unknown } })?.mock?.calls)), [...store]]);

  it("normal use: the report is stored without the name, and the log has only the count", async () => {
    const res = await telemetry(report({ [NAME]: "granted" }));
    expect(res.statusCode).toBeLessThan(300);
    expect(prismaMock.device.update).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ capabilities: expect.objectContaining({ grants: report().grants }) }) }),
    );
    expect(written()).not.toContain(NAME);
    expect(lines.join("")).not.toContain(NAME);
    expect(lines.join("")).toContain('"unknownNames":1');
  });

  it("pairing: the claim is accepted and kept without the name, and the log has only the count", async () => {
    const res = await claim(report({ [NAME]: "granted" }));
    expect(res.statusCode).toBe(202);
    expect(written()).toContain('accessibility');
    expect(written()).not.toContain(NAME);
    expect(lines.join("")).not.toContain(NAME);
    expect(lines.join("")).toContain('"unknownNames":1');
  });

  it("both routes refuse a bad value and 11 names, and repeat no name", async () => {
    for (const bad of [report({ [NAME]: "banana" }), report(many(11, "granted"))]) {
      for (const send of [telemetry, claim]) {
        const res = await send(bad);
        expect(res.statusCode).toBe(400);
        expect(res.json().error).toBe("invalid_capabilities");
        expect(res.body).not.toContain(NAME);
      }
    }
    expect(written()).not.toContain(NAME);
    expect(lines.join("")).not.toContain(NAME);
  });
});
