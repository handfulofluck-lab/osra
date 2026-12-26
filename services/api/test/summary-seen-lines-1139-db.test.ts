import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import type { FastifyInstance } from "fastify";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * ADR-0088 (#1139) on a real Postgres: the ten-minute summary skips the lines a parent had on the screen, for that
 * parent only. The six cases of 18 December, with the route, the sweep, the push and the alert list together. Runs on
 * the loopback, trust-only osra_test_* database CI provides, in its own schema. Synthetic rows only.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "summary_seen_1139";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The seen-lines tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "summary_seen_1139");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
const store = vi.hoisted(() => new Map<string, string>());
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({
    get: async (key: string) => store.get(key) ?? null,
    set: async (key: string, value: string, ...args: unknown[]) => {
      if (args.includes("NX") && store.has(key)) return null;
      store.set(key, value);
      return "OK";
    },
    del: async (key: string) => (store.delete(key) ? 1 : 0),
    // The rollover (two arguments and more) and the release of a claim (one argument).
    eval: async (_script: string, _keys: number, key: string, ...args: string[]) => {
      if (args.length > 1) { store.set(key, args[1]!); return 1; }
      return store.get(key) === args[0] && store.delete(key) ? 1 : 0;
    },
    lrange: async () => [],
  }),
  publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
  setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
}));
const live = vi.hoisted(() => [] as unknown[]);
vi.mock("../src/realtime/gateway.js", () => ({
  publishFamilyEvent: vi.fn(async (_family: string, event: unknown) => { live.push(event); }),
}));

const { prisma } = await import("../src/db.js");
const { authHeader, buildApp } = await import("./helpers.js");
const { runSocialAlertSummarySweep } = await import("../src/jobs/socialAlertSummary.js");
const { setPushProviders } = await import("../src/lib/push/notify.js");
const { applyRetention } = await import("../src/lib/usageModel.js");
const { summarySkipsSeenLines } = await import("../src/lib/seenLines.js");
const { alertsRoutes } = await import("../src/routes/alerts.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = new Date("2026-12-26T10:00:00.000Z");
const ago = (minutes: number) => new Date(NOW.getTime() - minutes * 60_000).toISOString();

describeDatabase("the summary skips what a parent saw (ADR-0088)", () => {
  let app: FastifyInstance;
  const pushed: string[] = [];

  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await promisify(execFile)(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
    app = await buildApp(alertsRoutes, "/v1/alerts");
  }, 120_000);
  afterEach(() => vi.unstubAllEnvs());
  afterAll(async () => {
    setPushProviders(null);
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  beforeEach(async () => {
    vi.stubEnv("SUMMARY_SKIPS_SEEN_LINES_ENABLED", "true");
    store.clear();
    live.length = 0;
    pushed.length = 0;
    await prisma.alert.deleteMany();
    await prisma.child.deleteMany();
    await prisma.parent.deleteMany();
    await prisma.family.deleteMany();
    await prisma.family.create({ data: { id: "fam", name: "Test", region: "EU" } });
    await prisma.child.create({ data: { id: "kid", familyId: "fam", displayName: "Kid", birthYear: 2015 } });
    for (const id of ["a", "b"]) await parent(id);
    setPushProviders([{
      platform: "android",
      send: async (token: string) => { pushed.push(token); return { ok: true }; },
    }]);
  });

  async function parent(id: string, role = "owner", permissions: string[] = []) {
    await prisma.parent.create({
      data: { id, familyId: "fam", email: `${id}@example.com`, displayName: id, passwordHash: "x", role, permissions },
    });
    await prisma.parentPushToken.create({ data: { parentId: id, token: id, platform: "android" } });
  }

  /** A chat alert whose window closed: `lines` flagged, the first `announced` already pushed. */
  async function chat(id: string, lines: string[], announced = 1, over: Record<string, unknown> = {}, severity = "warning") {
    for (const line of lines) {
      await prisma.socialEvent.create({ data: { id: line, childId: "kid", app: "whatsapp" } });
    }
    await prisma.alert.create({
      data: {
        id, childId: "kid", familyId: "fam", severity, category: "social_concern", title: "t", body: "b",
        attemptCount: lines.length, createdAt: new Date(ago(11)), lastActivityAt: new Date(ago(5)),
        metadata: {
          app: "whatsapp", contact: id, contactKey: id, flaggedCount: lines.length, pushedCount: announced,
          sourceEventIds: lines, windowStartedAt: ago(11), windowEndsAt: ago(1), summaryPending: true,
          pushDeliveryId: `${id}-first`, pushDeliverySeq: 1,
          pushDeliveries: [{ id: `${id}-first`, seq: 1, createdAt: ago(11) }], ...over,
        },
      },
    });
  }
  const as = (sub: string) => authHeader(app, "fam", sub);
  const saw = async (who: string, alertId: string, ...eventIds: string[]) =>
    (await app.inject({ method: "POST", url: `/v1/alerts/${alertId}/seen-lines`, headers: as(who), payload: { eventIds } })).statusCode;
  const sweep = (minutes = 0) => runSocialAlertSummarySweep(new Date(NOW.getTime() + minutes * 60_000), {
    SUMMARY_SKIPS_SEEN_LINES_ENABLED: process.env.SUMMARY_SKIPS_SEEN_LINES_ENABLED,
  } as NodeJS.ProcessEnv);
  const meta = async (id: string) => (await prisma.alert.findUniqueOrThrow({ where: { id } })).metadata as Record<string, any>;
  const listed = async (who: string, id: string) => {
    const res = await app.inject({ method: "GET", url: "/v1/alerts?ack=false", headers: as(who) });
    return (res.json().items as Array<{ id: string; metadata: Record<string, any> }>).find((a) => a.id === id)!.metadata;
  };

  // Mutant: count any seen line as all of them.
  it("case 1: a parent who saw only the first line still gets the summary", async () => {
    await chat("n", ["n1", "n2"]);
    expect(await saw("a", "n", "n1")).toBe(204);
    await sweep();
    expect(pushed.sort()).toEqual(["a", "b"]);
  });

  // Mutants: skip nobody; skip the whole family; leave the delivery in the list of the skipped parent.
  it("cases 2 and 5: a parent who saw both lines gets none, the other parent does", async () => {
    await chat("n", ["n1", "n2"]);
    await saw("a", "n", "n1", "n2");
    await sweep();
    expect(pushed).toEqual(["b"]);
    const delivery = (await meta("n")).pushDeliveryId as string;
    const mine = await listed("a", "n");
    expect(mine.pushDeliveryId).toBeUndefined();
    expect(mine.pushDeliveries.map((d: { id: string }) => d.id)).toEqual(["n-first"]);
    const theirs = await listed("b", "n");
    expect(theirs.pushDeliveryId).toBe(delivery);
    expect(theirs.pushDeliveries).toHaveLength(2);
    // What one parent saw reaches nobody: not the row, not the live event, not the other parent's list.
    expect(JSON.stringify([await meta("n"), live, theirs])).not.toMatch(/seenBy|skip|"parentId"/i);
    expect((await prisma.alert.findUniqueOrThrow({ where: { id: "n" } })).acknowledged).toBe(false);
  });

  // Mutant: compare counts instead of lines, or take the lines of the first alert only.
  it("two alerts of one app are one summary: only a parent who saw the open lines of both is skipped", async () => {
    await chat("n", ["n1", "n2"]);
    await chat("o", ["o1", "o2"]);
    await saw("a", "n", "n1", "n2");
    await saw("b", "n", "n2");
    await saw("b", "o", "o2");
    const run = await sweep();
    expect(run.pushed).toHaveLength(1);
    expect(run.pushed[0]!.delta).toBe(2);
    expect(pushed).toEqual(["a"]);
  });

  // Mutant: decide on the lines known when the parent looked, not on those of the summary.
  it("case 3: a line that arrives while the parent is reading is announced", async () => {
    await chat("n", ["n1", "n2", "n3"]);
    await saw("a", "n", "n1", "n2");
    await sweep();
    expect(pushed.sort()).toEqual(["a", "b"]);
  });

  // Mutant: treat a failed read of the marks as seen.
  it("case 4: nothing reported, or a failed read, means the summary is sent", async () => {
    await chat("n", ["n1", "n2"]);
    await saw("a", "n", "n1", "n2");
    await prisma.$executeRawUnsafe('ALTER TABLE "SocialLineSeen" RENAME TO "SocialLineSeenAway"');
    try {
      await sweep();
    } finally {
      await prisma.$executeRawUnsafe('ALTER TABLE "SocialLineSeenAway" RENAME TO "SocialLineSeen"');
    }
    expect(pushed.sort()).toEqual(["a", "b"]);
  });

  // Mutants: drop the critical check; drop the length check in waitingSourceEventIds.
  it("case 6: an urgent alert, or one whose lines can't all be named, is never skipped", async () => {
    await chat("n", ["n1", "n2"], 1, {}, "critical");
    await saw("a", "n", "n1", "n2");
    await sweep();
    expect(pushed.sort()).toEqual(["a", "b"]);
    pushed.length = 0;
    store.clear();
    await prisma.alert.deleteMany();
    await chat("o", ["o1", "o2"], 1, { flaggedCount: 3 });
    await saw("a", "o", "o1", "o2");
    await sweep();
    expect(pushed.sort()).toEqual(["a", "b"]);
  });

  // Mutants: open a new window, hold the push budget, or keep the row pending.
  it("when every parent saw everything there is no push and no new quiet window", async () => {
    await chat("n", ["n1", "n2"]);
    await saw("a", "n", "n2");
    await saw("b", "n", "n2");
    expect((await sweep()).pushed).toEqual([]);
    expect(pushed).toEqual([]);
    expect(await meta("n")).toMatchObject({ pushedCount: 2, summaryPending: false, windowEndsAt: ago(1), pushDeliveryId: "n-first" });
    expect([...store.keys()]).toEqual([]);
    await sweep(1);
    expect(pushed).toEqual([]);
  });

  // Mutant: count every parent of the family.
  it("a guardian without alerts does not keep the summary alive, and can't report lines", async () => {
    await parent("g", "guardian", ["social"]);
    await chat("n", ["n1", "n2"]);
    expect(await saw("g", "n", "n2")).toBe(403);
    await saw("a", "n", "n2");
    await saw("b", "n", "n2");
    await sweep();
    expect(pushed).toEqual([]);
    expect([...store.keys()]).toEqual([]);
  });

  // Mutants: store any id sent; look the alert up without the family.
  it("only lines of that alert and that family are stored, once", async () => {
    await chat("n", ["n1", "n2"]);
    await chat("o", ["o1"]);
    expect(await saw("a", "n", "n1", "n1", "o1", "made-up")).toBe(204);
    expect(await saw("a", "n", "n1")).toBe(204);
    expect(await prisma.socialLineSeen.findMany({ select: { parentId: true, socialEventId: true } }))
      .toEqual([{ parentId: "a", socialEventId: "n1" }]);
    expect(await saw("a", "nope", "n1")).toBe(404);
    const stranger = await app.inject({
      method: "POST", url: "/v1/alerts/n/seen-lines", payload: { eventIds: ["n2"] },
      headers: authHeader(app, "other", "x"),
    });
    expect([403, 404]).toContain(stranger.statusCode);
    const empty = await app.inject({ method: "POST", url: "/v1/alerts/n/seen-lines", headers: as("a"), payload: { eventIds: [] } });
    expect(empty.statusCode).toBe(400);
    expect(await prisma.socialLineSeen.count()).toBe(1);
  });

  // Mutants: on by default; any value turns it on; the switch only stops the marks, or only the sweep; the list
  // announces an old skipped summary once the switch is off.
  it("nothing is recorded and everybody is notified while the switch is off", async () => {
    for (const value of [undefined, "", "false", "1", "TRUE"]) {
      vi.stubEnv("SUMMARY_SKIPS_SEEN_LINES_ENABLED", value);
      expect(summarySkipsSeenLines()).toBe(false);
    }
    vi.stubEnv("SUMMARY_SKIPS_SEEN_LINES_ENABLED", undefined);
    await chat("n", ["n1", "n2"]);
    expect(await saw("a", "n", "n1", "n2")).toBe(204);
    expect(await prisma.socialLineSeen.count()).toBe(0);
    // Marks from a time when it was on have no effect either.
    await prisma.socialLineSeen.createMany({ data: ["n1", "n2"].map((socialEventId) => ({ parentId: "a", socialEventId })) });
    await sweep();
    expect(pushed.sort()).toEqual(["a", "b"]);
    expect(await prisma.alertSummarySkip.count()).toBe(0);
  });

  it("a summary skipped before the switch was turned off is not announced later", async () => {
    await chat("n", ["n1", "n2"]);
    await saw("a", "n", "n1", "n2");
    await sweep();
    expect(pushed).toEqual(["b"]);
    const sent = (await listed("b", "n")).pushDeliveryId;
    vi.stubEnv("SUMMARY_SKIPS_SEEN_LINES_ENABLED", undefined);
    const mine = await listed("a", "n");
    expect(mine.pushDeliveryId).not.toBe(sent);
    expect(mine.pushDeliveries.map((d: { id: string }) => d.id)).not.toContain(sent);
  });

  // Mutants: no retention; no cascade.
  it("the marks go after two days, and with the message or the parent", async () => {
    await chat("n", ["n1", "n2"]);
    await saw("a", "n", "n1", "n2");
    await saw("b", "n", "n1");
    await prisma.socialLineSeen.updateMany({ where: { parentId: "a", socialEventId: "n1" }, data: { createdAt: new Date(NOW.getTime() - 49 * 3_600_000) } });
    await prisma.socialLineSeen.updateMany({ where: { parentId: "a", socialEventId: "n2" }, data: { createdAt: new Date(NOW.getTime() - 47 * 3_600_000) } });
    await applyRetention(NOW);
    expect(await prisma.socialLineSeen.count({ where: { parentId: "a" } })).toBe(1);
    await prisma.socialEvent.delete({ where: { id: "n2" } });
    expect(await prisma.socialLineSeen.count({ where: { parentId: "a" } })).toBe(0);
    await prisma.parent.delete({ where: { id: "b" } });
    expect(await prisma.socialLineSeen.count()).toBe(0);
  });
});
