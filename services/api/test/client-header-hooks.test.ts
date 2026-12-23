import Fastify from "fastify";
import fastifyJwt from "@fastify/jwt";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { healthRoutes } from "../src/routes/health.js";
import { registerClientHeader } from "../src/middleware/clientHeader.js";
import { MockRedis, authHeader, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * ADR-0034 PR 1b at the hook, not only in the library.
 *
 * `registerClientHeader` is the production hook, mounted here on a small app the way `sessionGuardHook` is
 * mounted elsewhere — `server.ts` listens on import and cannot be imported by a test.
 */

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } };

async function appWith(policy?: string) {
  const previous = process.env.CLIENT_POLICY;
  if (policy === undefined) delete process.env.CLIENT_POLICY;
  else process.env.CLIENT_POLICY = policy;
  const app = Fastify({ logger: false });
  await app.register(fastifyJwt, { secret: "test-secret" });
  registerClientHeader(app);
  await app.register(healthRoutes);
  await app.register(deviceRoutes, { prefix: "/v1/devices" });
  await app.ready();
  // `delete`, not assigning `previous`: when it was unset that would set the STRING "undefined".
  if (previous === undefined) delete process.env.CLIENT_POLICY;
  else process.env.CLIENT_POLICY = previous;
  return app;
}

describe("claim 5 — with the policy empty, nothing is refused and everything is told `none`", () => {
  beforeEach(() => resetPrismaMock());

  it("a device route answers normally and carries X-OSRA-Update: none", async () => {
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.update.mockResolvedValue(DEVICE);

    const res = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...deviceHeader(app), "x-osra-client": "child-android/0.2.0+2 (full)" },
    });

    expect(res.statusCode).toBe(200);
    expect(res.headers["x-osra-update"]).toBe("none");
  });

  it("a malformed header is legacy, never a 400", async () => {
    // Decision 4/A3: anything not exactly the pattern is a client older than this change, and the server
    // answers it as today. Claude's f3 (a malformed header answered with 400) survived every row until
    // this one: the library row proved `parseClientHeader` returns null, and nothing proved the HOOK does
    // not refuse on the way in.
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.update.mockResolvedValue(DEVICE);

    const res = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...deviceHeader(app), "x-osra-client": "not-a-build/at-all" },
    });

    expect(res.statusCode).toBe(200);
    expect(res.headers["x-osra-update"]).toBe("none");
  });

  it("a legacy client is served exactly as today", async () => {
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.update.mockResolvedValue(DEVICE);

    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1", headers: deviceHeader(app) });

    expect(res.statusCode).toBe(200);
    expect(res.headers["x-osra-update"]).toBe("none");
  });
});

describe("claims 5 and 12 — the gate, and the routes it must never touch", () => {
  beforeEach(() => resetPrismaMock());

  it("a parent below min is refused on a normal route with 426 update_required", async () => {
    const app = await appWith('{"parent-app":{"min":3}}');
    prismaMock.device.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/devices",
      headers: { ...authHeader(app), "x-osra-client": "parent-app/0.1.0+2 (android)" },
    });

    expect(res.statusCode).toBe(426);
    expect(res.json()).toMatchObject({ error: "update_required", app: "parent-app", minBuild: 3 });
    expect(res.headers["x-osra-update"]).toBe("required");
  });

  it("claim 12 — /health still answers under the same gate", async () => {
    const app = await appWith('{"parent-app":{"min":3}}');

    const res = await app.inject({
      method: "GET",
      url: "/health",
      headers: { "x-osra-client": "parent-app/0.1.0+2 (android)" },
    });

    expect(res.statusCode).toBe(200);
    // The header still says the truth; the route is simply outside the gate.
    expect(res.headers["x-osra-update"]).toBe("required");
  });

  it("claim 6 (server half) — the child agent is never refused, even below min", async () => {
    const app = await appWith('{"child-android":{"min":5}}');
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.update.mockResolvedValue(DEVICE);

    const res = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...deviceHeader(app), "x-osra-client": "child-android/0.2.0+2 (full)" },
    });

    expect(res.statusCode).toBe(200);
    expect(res.headers["x-osra-update"]).toBe("required");
  });
});

describe("A3 / claim 10 — the build is written only by the device it belongs to", () => {
  beforeEach(() => resetPrismaMock());

  it("a device's own request records its build on its own row", async () => {
    // ADR-0060 (#1683): the write is one SQL statement (`lib/deviceBuildHistory.ts`) that also keeps the previous
    // build and adds a history row; what it does on a real database is pinned in
    // `device-build-history-1683-db.test.ts`. Here: the hook sends THIS device's id and THIS request's values.
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.update.mockResolvedValue(DEVICE);
    prismaMock.$queryRaw.mockResolvedValue([]);

    await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...deviceHeader(app), "x-osra-client": "child-android/0.2.0+7 (full)" },
    });

    // The change statement (the prune that follows it in the same transaction carries only the device id).
    const sql = prismaMock.$queryRaw.mock.calls
      .map((c: unknown[]) => c[0] as { values?: unknown[]; strings?: string[] })
      .find((q) => (q?.strings ?? []).join("$").includes('UPDATE "Device"'));
    expect(sql?.values).toEqual(expect.arrayContaining(["dev-1", "child-android", "0.2.0", 7, "full"]));
  });

  it("the write's change guard is null-safe, so a first report is not skipped", async () => {
    // Claude's advisory 1, and the trap inside it: `column != value` is not true for a NULL column, so a device
    // reporting its build for the first time would never satisfy it. Every field uses `IS DISTINCT FROM`.
    // Mutant: `"clientBuild" <> $n` → this row fails here, and the first-report row in the -db test fails.
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.$queryRaw.mockResolvedValue([]);

    await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...deviceHeader(app), "x-osra-client": "child-android/0.2.0+7 (full)" },
    });

    const text = prismaMock.$queryRaw.mock.calls
      .map((c: unknown[]) => ((c[0] as { strings?: string[] })?.strings ?? []).join("$"))
      .find((t: string) => t.includes('UPDATE "Device"')) ?? "";
    for (const column of ["clientApp", "clientVersion", "clientBuild", "clientFlavour"]) {
      expect(text).toContain(`"${column}" IS DISTINCT FROM`);
    }
  });

  it("a parent's build write is guarded the same way, on its own push-token rows", async () => {
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.parentPushToken.updateMany.mockResolvedValue({ count: 0 });

    await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...authHeader(app), "x-osra-client": "parent-app/0.9.0+9 (android)" },
    });

    const call = prismaMock.parentPushToken.updateMany.mock.calls.at(-1)?.[0];
    expect(call?.where).toEqual({
      parentId: expect.any(String),
      OR: [
        { OR: [{ clientApp: null }, { clientApp: { not: "parent-app" } }] },
        { OR: [{ clientVersion: null }, { clientVersion: { not: "0.9.0" } }] },
        { OR: [{ clientBuild: null }, { clientBuild: { not: 9 } }] },
        { OR: [{ clientFlavour: null }, { clientFlavour: { not: "android" } }] },
      ],
    });
    // ADR-0060 decision 5: the parent's version string is kept beside its build.
    expect(call?.data).toEqual({ clientApp: "parent-app", clientVersion: "0.9.0", clientBuild: 9, clientFlavour: "android" });
  });

  it("claim 10 — a PARENT's request to the same device leaves the stored build alone", async () => {
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.update.mockResolvedValue(DEVICE);

    await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...authHeader(app), "x-osra-client": "parent-app/0.9.0+9 (android)" },
    });

    const deviceWrites = [...prismaMock.device.update.mock.calls, ...prismaMock.device.updateMany.mock.calls].map(
      (c) => c[0]?.data ?? {},
    );
    expect(deviceWrites.some((d) => d.clientBuild !== undefined)).toBe(false);
    // ADR-0060: nor the one-statement build write, which is the only raw query this hook makes.
    expect(prismaMock.$queryRaw).not.toHaveBeenCalled();
  });
});

describe("#2027: the language the parent's app shows is kept for the messages an SOS sends", () => {
  beforeEach(() => resetPrismaMock());

  // Mutant: write on every request, believe a caller that is not the parent app, or store any tag it sends.
  it("stores a supported language from the parent app only, and only when it changes", async () => {
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.parentPushToken.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.parent.updateMany.mockResolvedValue({ count: 1 });
    const get = (headers: Record<string, string>) =>
      app.inject({ method: "GET", url: "/v1/devices/dev-1", headers });
    const client = { "x-osra-client": "parent-app/0.9.0+9 (android)" };

    await get({ ...authHeader(app), ...client, "accept-language": "tr-TR" });
    expect(prismaMock.parent.updateMany).toHaveBeenCalledTimes(1);
    const call = prismaMock.parent.updateMany.mock.calls[0][0];
    expect(call.data).toEqual({ language: "tr" });
    expect(call.where.OR).toEqual([{ language: null }, { language: { not: "tr" } }]);

    await get({ ...authHeader(app), ...client, "accept-language": "de" });
    await get({ ...authHeader(app), ...client });
    await get({ ...authHeader(app), "accept-language": "tr" });
    await get({ ...deviceHeader(app), "x-osra-client": "child-android/0.2.0+2 (full)", "accept-language": "tr" });
    expect(prismaMock.parent.updateMany).toHaveBeenCalledTimes(1);
  });

  // Mutants: accept any known app for a parent, or any caller that names the parent app. Each half has its own case.
  it.each([
    ["a parent with another app", "parent", "child-android/0.2.0+2 (full)", 0],
    ["a device that names the parent app", "device", "parent-app/0.9.0+9 (android)", 0],
    ["a parent with the parent app", "parent", "parent-app/0.9.0+9 (android)", 1],
  ])("%s", async (_who, caller, client, writes) => {
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.parentPushToken.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.parent.updateMany.mockResolvedValue({ count: 1 });
    const auth = caller === "parent" ? authHeader(app) : deviceHeader(app);
    await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...auth, "x-osra-client": client, "accept-language": "tr" },
    });
    expect(prismaMock.parent.updateMany).toHaveBeenCalledTimes(writes);
  });

  it("still answers the request when the write fails", async () => {
    const app = await appWith(undefined);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.parent.updateMany.mockRejectedValue(new Error("db down"));
    const res = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: { ...authHeader(app), "x-osra-client": "parent-app/0.9.0+9 (android)", "accept-language": "ar" },
    });
    expect(res.statusCode).toBe(200);
  });
});
