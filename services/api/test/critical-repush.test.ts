import type { FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { runCriticalRepush } from "../src/jobs/criticalRepush.js";
import { notifyParentsOfAlert, setPushProviders } from "../src/lib/push/notify.js";
import { getRedis } from "../src/redis.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #2088: a critical alert no parent phone has fetched is pushed again after 3, 10, 30 and 60 minutes.
 *
 * Mutants: no `alertsFetchedByParent` in the route -> the "fetched" rows push on; no look-up after the plan in
 * `rememberUnreadCritical` -> the open-app row pushes; no claim -> the two-instance row pushes twice.
 */
const START = new Date("2026-12-24T10:00:00Z").getTime();
const at = (minutes: number) => new Date(START + minutes * 60_000);

describe("a critical alert that no parent phone has fetched", () => {
  let app: FastifyInstance;
  let store: Map<string, string>;
  let due: Map<string, number>;
  let pushes: number;
  let alert: Record<string, unknown>;

  beforeEach(async () => {
    resetPrismaMock();
    vi.stubEnv("CRITICAL_REPEAT_ENABLED", "1");
    vi.useFakeTimers({ now: START, toFake: ["Date"] });
    store = new Map();
    due = new Map();
    pushes = 0;
    alert = {
      id: "alert-1", childId: "c1", familyId: "fam-1", severity: "critical", category: "tamper", title: "t", body: "b",
      metadata: { type: "app_uninstalled" }, acknowledged: false, heldDuringSetup: false, createdAt: at(0), lastActivityAt: at(0),
    };
    const redis = getRedis() as unknown as MockRedis & Record<string, unknown>;
    redis.get.mockImplementation(async (k: string) => store.get(k) ?? null);
    redis.set.mockImplementation(async (...args: unknown[]) => {
      if (args.includes("NX") && store.has(String(args[0]))) return null;
      store.set(String(args[0]), String(args[1]));
      return "OK";
    });
    redis.del.mockImplementation(async (...ks: string[]) => ks.filter((k) => store.delete(k)).length);
    redis.zadd = vi.fn(async (_k: string, score: number, id: string) => { due.set(id, Number(score)); return 1; });
    redis.zrem = vi.fn(async (_k: string, ...ids: string[]) => ids.filter((id) => due.delete(id)).length);
    redis.zrangebyscore = vi.fn(async (_k: string, _min: number, max: number) => [...due].filter(([, s]) => s <= max).map(([id]) => id));
    prismaMock.parent.findMany.mockImplementation(async () => [{ id: "p1", sessionVersion: 0, notificationLevels: null }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([{ id: "t1", parentId: "p1", token: "tok", platform: "android", sessionVersion: 0 }]);
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.alert.findUnique.mockImplementation(async () => alert);
    prismaMock.alert.findMany.mockImplementation(async () => [alert]);
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "p1", familyId: "fam-1", role: "owner", permissions: [], sessionVersion: 0, emailVerifiedAt: new Date(0) });
    setPushProviders([{ platform: "android", send: async () => { pushes += 1; return { ok: true }; } }]);
    app = await buildApp((a) => a.register(alertsRoutes, { prefix: "/v1/alerts" }));
  });
  afterEach(async () => {
    vi.useRealTimers();
    vi.unstubAllEnvs();
    setPushProviders(null);
    await app.close();
  });

  const push = () => notifyParentsOfAlert("fam-1", alert as never, undefined, undefined);
  const read = async () => {
    const token = app.jwt.sign({ sub: "p1", familyId: "fam-1", role: "parent", familyRole: "owner", jti: "j1", sv: 0 });
    const res = await app.inject({ method: "GET", url: "/v1/alerts?ack=false", headers: { authorization: `Bearer ${token}` } });
    expect(res.statusCode).toBe(200);
    await new Promise((r) => setImmediate(r));
  };
  const run = async (minutes: number) => (await runCriticalRepush(at(minutes))).pushed.length;

  it("is pushed again after 3, 10, 30 and 60 minutes, then never again", async () => {
    await push();
    const sentAt: number[] = [];
    for (let minute = 0; minute <= 180; minute += 0.5) if (await run(minute)) sentAt.push(minute);
    expect(sentAt).toEqual([3, 10, 30, 60]);
    expect(pushes).toBe(5);
    expect(due.size).toBe(0);
  });

  it("is not pushed again once a parent phone has fetched it, before or after the first repeat", async () => {
    await push();
    await read();
    expect(await run(5)).toBe(0);
    alert = { ...alert, id: "alert-2" };
    await push();
    expect(await run(3)).toBe(1);
    await read();
    expect(await run(200)).toBe(0);
  });

  it("is not pushed again when an open app fetched it before the push went out", async () => {
    await read();
    await push();
    expect(await run(5)).toBe(0);
  });

  it("a newer event on the same alert starts again, although the older one was fetched", async () => {
    await read();
    alert = { ...alert, lastActivityAt: at(1) };
    await push();
    expect(await run(5)).toBe(1);
  });

  it("a refused read ends nothing", async () => {
    await push();
    const res = await app.inject({ method: "GET", url: "/v1/alerts?ack=false", headers: { authorization: "Bearer expired" } });
    expect(res.statusCode).toBe(401);
    expect(await run(3)).toBe(1);
  });

  it("stops when a parent marked it as seen", async () => {
    await push();
    alert.acknowledged = true;
    expect(await run(3)).toBe(0);
    expect(due.size).toBe(0);
  });

  it("two instances send one push, and a long stop of the server gives one push, not four", async () => {
    await push();
    await Promise.all([runCriticalRepush(at(3)), runCriticalRepush(at(3))]);
    expect(pushes).toBe(2);
    expect(await run(59)).toBe(1);
    expect(await run(59.5)).toBe(0);
    expect(await run(60)).toBe(1);
  });

  it("goes to nobody who was left out or signed out since the first push", async () => {
    await notifyParentsOfAlert("fam-1", alert as never, undefined, { excludeParentId: "p9" });
    await run(3);
    expect(prismaMock.parent.findMany.mock.calls.at(-1)![0].where.id).toEqual({ not: "p9" });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "p1", sessionVersion: 1, notificationLevels: null }] as never);
    const before = pushes;
    await run(10);
    expect(pushes).toBe(before);
  });

  it("a repeat goes to the chosen parents only, never to a guardian", async () => {
    await notifyParentsOfAlert("fam-1", alert as never, undefined, { onlyParentIds: ["p1"] });
    expect(await run(3)).toBe(1);
    expect(prismaMock.parent.findMany.mock.calls.at(-1)![0].where).toMatchObject({
      AND: [{ id: { in: ["p1"] } }],
      role: { in: ["owner", "co-parent"] },
    });
  });

  it("an iPhone gets the first push and no repeat", async () => {
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t1", parentId: "p1", token: "tok", platform: "android", sessionVersion: 0 },
      { id: "t2", parentId: "p1", token: "tok-ios", platform: "ios", sessionVersion: 0 },
    ]);
    await push();
    expect(pushes).toBe(2);
    await run(3);
    expect(pushes).toBe(3);
  });

  it("nothing is planned while the switch is off", async () => {
    vi.stubEnv("CRITICAL_REPEAT_ENABLED", "");
    await push();
    expect(pushes).toBe(1);
    expect(due.size).toBe(0);
  });

  it("an SOS and an alert that is not critical are never planned", async () => {
    alert = { ...alert, category: "sos" };
    await push();
    alert = { ...alert, category: "tamper", severity: "warning" };
    await push();
    expect(due.size).toBe(0);
  });

  it("without Redis the first push still goes out", async () => {
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockRejectedValue(new Error("down"));
    await push();
    expect(pushes).toBe(1);
  });
});
