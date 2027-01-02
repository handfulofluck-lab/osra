import type { FastifyInstance } from "fastify";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { runCriticalRepush } from "../src/jobs/criticalRepush.js";
import { notifyParentsOfAlert, setPushProviders } from "../src/lib/push/notify.js";
import { UNREAD_CRITICAL_DUE, UNREAD_CRITICAL_SCRIPTS, unreadCriticalKey } from "../src/lib/push/unread-critical.js";
import { getRedis } from "../src/redis.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { MockRedis, buildApp, evalSessionVersionScript, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #2088: a critical alert is pushed again after 3, 10, 30 and 60 minutes, to each parent whose phone has not fetched it.
 *
 * Every row runs twice: against `MemoryRedis` below, and against a real Redis when `OSRA_TEST_REDIS_URL` is set (CI),
 * where the scripts themselves run.
 *
 * Mutants: no `alertsFetchedByParent` in the route; `advance` without its comparison; `fetched` without the version;
 * `skipParentIds` left out, or read before the repeat is taken; a fetch that ends the plan for everybody.
 */
const redisUrl = process.env.OSRA_TEST_REDIS_URL;
if (process.env.OSRA_REQUIRE_REDIS_TESTS === "1" && !redisUrl) throw new Error("OSRA_TEST_REDIS_URL is required when OSRA_REQUIRE_REDIS_TESTS=1");
if (redisUrl && !["127.0.0.1", "localhost", "[::1]"].includes(new URL(redisUrl).hostname)) throw new Error("this test needs a loopback Redis");

interface Backend {
  eval(script: string, keys: number, ...args: (string | number)[]): Promise<unknown>;
  hgetall(key: string): Promise<Record<string, string>>;
  zrangebyscore(key: string, min: number, max: number, ...limit: (string | number)[]): Promise<string[]>;
  clear(): Promise<void>;
}

/** The four scripts in TypeScript, so that the rows also run where there is no Redis. */
class MemoryRedis implements Backend {
  private hashes = new Map<string, Record<string, string>>();
  private due = new Map<string, number>();
  private readonly plan = ["version", "first", "sent", "family", "bypass", "exclude", "only"];

  async eval(script: string, _keys: number, ...raw: (string | number)[]): Promise<number> {
    const [key, , id, ...a] = raw.map(String);
    const h = this.hashes.get(key) ?? {};
    this.hashes.set(key, h);
    const stop = () => { for (const f of this.plan) delete h[f]; this.due.delete(id); };
    if (script === UNREAD_CRITICAL_SCRIPTS.plan) {
      const [version, first, dueAt, , family, bypass, exclude, only] = a;
      if (h.version && Number(h.version) > Number(version)) return 0;
      Object.assign(h, { version, first, sent: "0", family, bypass, exclude, only });
      this.due.set(id, Number(dueAt));
      return 1;
    }
    if (script === UNREAD_CRITICAL_SCRIPTS.fetched) {
      const [parent, version] = a;
      h[`fetched:${parent}`] = String(Math.max(Number(h[`fetched:${parent}`] ?? 0), Number(version)));
      return 1;
    }
    if (script === UNREAD_CRITICAL_SCRIPTS.advance) {
      const [version, first, sent, newSent, next] = a;
      if (h.version !== version || h.first !== first || h.sent !== sent) return 0;
      if (next === "") stop();
      else { h.sent = newSent; this.due.set(id, Number(next)); }
      return 1;
    }
    if (script === UNREAD_CRITICAL_SCRIPTS.end) {
      if ((h.version ?? "") !== a[0] || (h.first ?? "") !== a[1]) return 0;
      stop();
      return 1;
    }
    throw new Error("unknown script");
  }
  async hgetall(key: string) { return { ...(this.hashes.get(key) ?? {}) }; }
  async zrangebyscore(_key: string, min: number, max: number) {
    return [...this.due].filter(([, score]) => score >= min && score <= max).map(([id]) => id);
  }
  async clear() { this.hashes.clear(); this.due.clear(); }
}

async function realRedis(): Promise<Backend & { quit(): Promise<unknown> }> {
  const { Redis } = await vi.importActual<typeof import("ioredis")>("ioredis");
  const client = new Redis(redisUrl!, { maxRetriesPerRequest: 2 });
  return Object.assign(client, {
    clear: async () => { await client.del(UNREAD_CRITICAL_DUE, unreadCriticalKey("alert-1"), unreadCriticalKey("alert-2")); },
  }) as unknown as Backend & { quit(): Promise<unknown> };
}

const START = new Date("2026-12-24T10:00:00Z").getTime();
const at = (minutes: number) => new Date(START + minutes * 60_000);

describe.sequential.each(redisUrl ? ["memory", "real Redis"] : ["memory"])("a critical alert that a parent phone has not fetched (%s)", (kind) => {
  let app: FastifyInstance;
  let backend: Backend & { quit?(): Promise<unknown> };
  let pushes: number;
  /** The tokens that got a push, in order. */
  let reached: string[];
  let parents: Array<{ id: string; sessionVersion: number; notificationLevels: null }>;
  let alert: Record<string, unknown>;

  beforeAll(async () => {
    backend = kind === "memory" ? new MemoryRedis() : await realRedis();
  });
  afterAll(async () => {
    await backend.quit?.();
  });

  beforeEach(async () => {
    await backend.clear();
    resetPrismaMock();
    vi.stubEnv("CRITICAL_REPEAT_ENABLED", "1");
    vi.useFakeTimers({ now: START, toFake: ["Date"] });
    pushes = 0;
    reached = [];
    parents = [{ id: "p1", sessionVersion: 0, notificationLevels: null }];
    alert = {
      id: "alert-1", childId: "c1", familyId: "fam-1", severity: "critical", category: "tamper", title: "t", body: "b",
      metadata: { type: "app_uninstalled" }, acknowledged: false, heldDuringSetup: false, createdAt: at(0), lastActivityAt: at(0),
    };
    const redis = getRedis() as unknown as MockRedis & Record<string, unknown>;
    redis.get.mockImplementation(async () => null);
    redis.set.mockImplementation(async () => "OK");
    // Every other script on this path is the session version's; those rows only need "not revoked".
    const ours = new Set<string>(Object.values(UNREAD_CRITICAL_SCRIPTS));
    redis.eval.mockImplementation(async (...args: unknown[]) =>
      ours.has(String(args[0])) ? backend.eval(...(args as [string, number, ...string[]])) : (await evalSessionVersionScript(redis, args[0], args[2], args[3], args[4])) ?? null,
    );
    redis.hgetall.mockImplementation((key: string) => backend.hgetall(key));
    redis.zrangebyscore = vi.fn((key: string, min: number, max: number, ...limit: (string | number)[]) => backend.zrangebyscore(key, min, max, ...limit));
    // As the database answers `id`, so that a parent who is left out is really left out.
    prismaMock.parent.findMany.mockImplementation((async ({ where }: { where: { id?: { not?: string; notIn?: string[] } } }) =>
      parents.filter((p) => p.id !== where.id?.not && !where.id?.notIn?.includes(p.id))) as never);
    prismaMock.parentPushToken.findMany.mockResolvedValue([{ id: "t1", parentId: "p1", token: "tok", platform: "android", sessionVersion: 0 }]);
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.alert.findUnique.mockImplementation(async () => alert);
    prismaMock.alert.findMany.mockImplementation(async () => [alert]);
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "p1", familyId: "fam-1", role: "owner", permissions: [], sessionVersion: 0, emailVerifiedAt: new Date(0) });
    setPushProviders([{ platform: "android", send: async (token: string) => { pushes += 1; reached.push(token); return { ok: true }; } }]);
    app = await buildApp((a) => a.register(alertsRoutes, { prefix: "/v1/alerts" }));
  });
  afterEach(async () => {
    await backend.clear();
    vi.useRealTimers();
    vi.unstubAllEnvs();
    setPushProviders(null);
    await app.close();
  });

  const push = () => notifyParentsOfAlert("fam-1", alert as never, undefined, undefined);
  /** Alerts with a repeat still planned. */
  const planned = async () => (await backend.zrangebyscore(UNREAD_CRITICAL_DUE, 0, START * 2)).length;
  const read = async (parentId = "p1") => {
    const token = app.jwt.sign({ sub: parentId, familyId: "fam-1", role: "parent", familyRole: "owner", jti: "j1", sv: 0 });
    const res = await app.inject({ method: "GET", url: "/v1/alerts?ack=false", headers: { authorization: `Bearer ${token}` } });
    expect(res.statusCode).toBe(200);
    await new Promise((r) => setTimeout(r, kind === "memory" ? 0 : 30));
  };
  const run = async (minutes: number) => (await runCriticalRepush(at(minutes))).pushed.length;

  it("is pushed again after 3, 10, 30 and 60 minutes, then never again", async () => {
    await push();
    const sentAt: number[] = [];
    for (let minute = 0; minute <= 180; minute += 0.5) if (await run(minute)) sentAt.push(minute);
    expect(sentAt).toEqual([3, 10, 30, 60]);
    expect(pushes).toBe(5);
    expect(await planned()).toBe(0);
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

  // Codex, osra-security#243, 24 Dec: both cases failed at cb77e0ce76.
  it("a parent who fetches while the job waits for the database gets no later repeat", async () => {
    await push();
    prismaMock.alert.findUnique.mockImplementationOnce((async () => {
      await read();
      return alert;
    }) as never);
    expect(await run(3)).toBe(0);
    expect(await run(10)).toBe(0);
    expect(await run(30)).toBe(0);
    expect(await run(60)).toBe(0);
    expect(pushes).toBe(1);
  });

  it("an old list that arrives late does not end the repeats of a newer event, and the new list does", async () => {
    const old = { ...alert };
    await push();
    vi.setSystemTime(at(1));
    alert = { ...alert, lastActivityAt: at(1) };
    await push();
    prismaMock.alert.findMany.mockImplementationOnce((async () => [old]) as never);
    await read();
    expect(await run(4)).toBe(1);
    expect(pushes).toBe(3);
    await read();
    expect(await run(200)).toBe(0);
  });

  it("an old list read after a newer one takes nothing back", async () => {
    const old = { ...alert };
    alert = { ...alert, lastActivityAt: at(1) };
    await read();
    prismaMock.alert.findMany.mockImplementationOnce((async () => [old]) as never);
    await read();
    await push();
    expect(await run(3)).toBe(0);
    expect(pushes).toBe(1);
  });

  it("a job that waited for the database leaves the plan of a newer event alone", async () => {
    await push();
    prismaMock.alert.findUnique.mockImplementationOnce((async () => {
      vi.setSystemTime(at(3));
      const before = alert;
      alert = { ...alert, lastActivityAt: at(3) };
      await push();
      return { ...before, acknowledged: true };
    }) as never);
    expect(await run(3)).toBe(0);
    expect(await run(5)).toBe(0);
    expect(await run(6)).toBe(1);
  });

  // Codex, osra-security#243, 24 Dec: both cases failed at 61ac46bb0a. Mutant: `takeDueRepeat` without the look at the time.
  it("a job that reads the plan after another job took the repeat does not use up the next one", async () => {
    await push();
    const redis = getRedis() as unknown as MockRedis;
    let winner = -1;
    redis.hgetall.mockImplementationOnce(async (key: string) => {
      winner = await run(3);
      return backend.hgetall(key);
    });
    expect(await run(3)).toBe(0);
    expect(winner).toBe(1);
    expect(await run(10)).toBe(1);
  });

  it("a newer event between the due list and the plan gets its first repeat after three minutes, not at once", async () => {
    await push();
    const redis = getRedis() as unknown as MockRedis;
    redis.hgetall.mockImplementationOnce(async (key: string) => {
      vi.setSystemTime(at(3));
      alert = { ...alert, lastActivityAt: at(3) };
      await push();
      return backend.hgetall(key);
    });
    expect(await run(3)).toBe(0);
    expect(await run(6)).toBe(1);
  });

  const twoParents = () => {
    parents = ["p1", "p2"].map((id) => ({ id, sessionVersion: 0, notificationLevels: null }));
    prismaMock.parentPushToken.findMany.mockImplementation((async ({ where }: { where: { parentId: { in: string[] } } }) =>
      where.parentId.in.map((id) => ({ id: `t-${id}`, parentId: id, token: `tok-${id}`, platform: "android", sessionVersion: 0 }))) as never);
    prismaMock.parent.findUnique.mockImplementation((async ({ where }: { where: { id: string } }) => ({
      id: where.id, familyId: "fam-1", role: "owner", permissions: [], sessionVersion: 0, emailVerifiedAt: new Date(0),
    })) as never);
  };

  it("one parent's phone has it, the other's does not: the other still gets every repeat", async () => {
    twoParents();
    await push();
    expect(reached.sort()).toEqual(["tok-p1", "tok-p2"]);
    reached = [];
    await read("p1");
    expect(await run(3)).toBe(1);
    expect(await run(10)).toBe(1);
    expect(reached).toEqual(["tok-p2", "tok-p2"]);
    await read("p2");
    expect(await run(30)).toBe(0);
    expect(await run(60)).toBe(0);
    expect(reached).toEqual(["tok-p2", "tok-p2"]);
  });

  it("a newer event counts for both again, also for the parent who had the older one", async () => {
    twoParents();
    await push();
    await read("p1");
    vi.setSystemTime(at(1));
    alert = { ...alert, lastActivityAt: at(1) };
    await push();
    reached = [];
    await read("p2");
    expect(await run(4)).toBe(1);
    expect(reached).toEqual(["tok-p1"]);
  });

  // Codex, osra-security#293, 2 Jan. Mutant: a plan that ends when the row is newer than the version that was pushed.
  it("a change that nobody was told of keeps the clock, and the parent who has the alert stays quiet", async () => {
    twoParents();
    await push();
    await read("p1");
    alert = { ...alert, lastActivityAt: at(2) };
    reached = [];
    expect(await run(3)).toBe(1);
    expect(await run(10)).toBe(1);
    expect(reached).toEqual(["tok-p2", "tok-p2"]);
    await read("p2");
    expect(await run(30)).toBe(0);
  });

  it("a repeat just before the push of a newer event takes that push from nobody", async () => {
    twoParents();
    await push();
    await read("p1");
    alert = { ...alert, lastActivityAt: at(2) };
    reached = [];
    expect(await run(3)).toBe(1);
    expect(reached).toEqual(["tok-p2"]);
    vi.setSystemTime(at(3.1));
    reached = [];
    await push();
    expect(reached.sort()).toEqual(["tok-p1", "tok-p2"]);
    reached = [];
    expect(await run(6)).toBe(0);
    expect(await run(6.2)).toBe(1);
    expect(reached.sort()).toEqual(["tok-p1", "tok-p2"]);
  });

  it("a fetch in the moment the repeat is taken still counts", async () => {
    twoParents();
    await push();
    reached = [];
    const evaluate = backend.eval.bind(backend);
    const spy = vi.spyOn(backend, "eval").mockImplementation(async (...args) => {
      const taken = await evaluate(...args);
      if (args[0] === UNREAD_CRITICAL_SCRIPTS.advance) await read("p1");
      return taken;
    });
    expect(await run(3)).toBe(1);
    spy.mockRestore();
    expect(reached).toEqual(["tok-p2"]);
  });

  it("marked as seen by one parent, it rings at nobody's again", async () => {
    twoParents();
    await push();
    await read("p1");
    alert.acknowledged = true;
    reached = [];
    expect(await run(3)).toBe(0);
    expect(reached).toEqual([]);
    expect(await planned()).toBe(0);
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
    expect(await planned()).toBe(0);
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
    expect(await planned()).toBe(0);
  });

  it("an SOS and an alert that is not critical are never planned", async () => {
    alert = { ...alert, category: "sos" };
    await push();
    alert = { ...alert, category: "tamper", severity: "warning" };
    await push();
    expect(await planned()).toBe(0);
  });

  it("without Redis the first push still goes out", async () => {
    const redis = getRedis() as unknown as MockRedis;
    redis.eval.mockRejectedValue(new Error("down"));
    await push();
    expect(pushes).toBe(1);
  });
});
