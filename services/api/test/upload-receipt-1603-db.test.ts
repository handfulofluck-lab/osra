import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp } from "./helpers.js";

/**
 * ADR-0089 (#1603): a message or search sent again after a lost reply counts once. On real PostgreSQL, because the
 * receipt's key and its token decide what happens when two requests carry the same ID. All data is made up.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "upload_receipt_1603";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The upload receipt tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (target) target.searchParams.set("schema", SCHEMA);
const schemaUrl = target?.toString() ?? "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  // Remembers its keys, unlike the plain mock: the alert functions group by them.
  class Redis extends MockRedis {
    private readonly keys = new Map<string, string>();
    override get = vi.fn(async (key: string) => this.keys.get(key) ?? null);
    override set = vi.fn(async (...args: unknown[]) => {
      const [key, value, ...flags] = args.map(String) as [string, string, ...string[]];
      if (flags.includes("NX") ? this.keys.has(key) : flags.includes("XX") && !this.keys.has(key)) return null;
      this.keys.set(key, value);
      return "OK";
    });
    override del = vi.fn(async (...keys: string[]) => keys.filter((key) => this.keys.delete(key)).length);
    /** Only the script that publishes an opened alert window. */
    override eval = vi.fn(async (...args: unknown[]): Promise<unknown> => {
      if (!String(args[0]).includes("redis.call('SET', KEYS[1], ARGV[1]")) return null;
      this.keys.set(String(args[2]), String(args[4]));
      return [];
    });
  }
  return { Redis };
});

/** Where a case can stop the server or hold a request; everything else is the real code. */
const hooks = vi.hoisted(() => ({
  check: null as null | (() => Promise<void>),
  beforeAlert: null as null | (() => Promise<void>),
  afterAlert: null as null | (() => Promise<void>),
  push: null as null | (() => Promise<void>),
  checks: 0,
  pushes: [] as string[],
  deliveries: [] as Array<{ id: unknown; seq: unknown }>,
}));
vi.mock("../src/lib/aiEngine.js", async (original) => {
  const real = await original<typeof import("../src/lib/aiEngine.js")>();
  return {
    ...real,
    askAiEngine: async (...args: Parameters<typeof real.askAiEngine>) => {
      hooks.checks += 1;
      const held = hooks.check;
      hooks.check = null;
      await held?.();
      return real.askAiEngine(...args);
    },
  };
});
const around = async <T>(run: () => Promise<T>): Promise<T> => {
  const { beforeAlert, afterAlert } = hooks;
  hooks.beforeAlert = hooks.afterAlert = null;
  await beforeAlert?.();
  const result = await run();
  await afterAlert?.();
  return result;
};
vi.mock("../src/lib/socialAlertWindow.js", async (original) => {
  const real = await original<typeof import("../src/lib/socialAlertWindow.js")>();
  return { ...real, recordFlaggedSocialAlert: (input: Parameters<typeof real.recordFlaggedSocialAlert>[0]) => around(() => real.recordFlaggedSocialAlert(input)) };
});
vi.mock("../src/lib/searchAlertWindow.js", async (original) => {
  const real = await original<typeof import("../src/lib/searchAlertWindow.js")>();
  return { ...real, recordFlaggedSearchAlert: (input: Parameters<typeof real.recordFlaggedSearchAlert>[0]) => around(() => real.recordFlaggedSearchAlert(input)) };
});
vi.mock("../src/lib/push/notify.js", async (original) => {
  const real = await original<typeof import("../src/lib/push/notify.js")>();
  return {
    ...real,
    notifyParentsOfAlert: async (...args: Parameters<typeof real.notifyParentsOfAlert>) => {
      const held = hooks.push;
      hooks.push = null;
      await held?.();
      hooks.pushes.push(String((args[1] as { id?: string }).id));
      const metadata = (args[1] as { metadata?: Record<string, unknown> }).metadata;
      hooks.deliveries.push({ id: metadata?.pushDeliveryId, seq: metadata?.pushDeliverySeq });
      return real.notifyParentsOfAlert(...args);
    },
  };
});

const { prisma } = await import("../src/db.js");
const { signV2 } = await import("../src/lib/internalAuth.js");
const { socialRoutes } = await import("../src/routes/social.js");
const { contentRoutes } = await import("../src/routes/content.js");
const { familyRoutes } = await import("../src/routes/family.js");
const { defaultRuleSetRow } = await import("../src/lib/defaultRules.js");
const { addEventNotices } = await import("../src/lib/socialAlertWindow.js");
const { purgeUploadReceipts, UPLOAD_RECEIPT_RETENTION_MS } = await import("../src/lib/uploadReceipt.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;

const FLAGGED = "seriously you should kill yourself";
const WARNING_SEARCH = "vape shop";
const HARMLESS = "see you at the park";
const stop = async () => { throw new Error("the server stopped here"); };

describeDatabase("an upload sent again after a lost reply (#1603)", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let familyId: string;
  let parentId: string;
  let childId: string;
  let device: { id: string; secret: string };

  beforeAll(async () => {
    vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
    vi.stubEnv("INTERNAL_HMAC_SECRET", "test-".repeat(8));
    vi.stubEnv("AI_ENGINE_URL", "");
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
      shell: process.platform === "win32",
      maxBuffer: 4 * 1024 * 1024,
    });
    app = await buildApp(async (instance) => {
      await instance.register(socialRoutes, { prefix: "/v1/social" });
      await instance.register(contentRoutes, { prefix: "/v1/content" });
      await instance.register(familyRoutes, { prefix: "/v1/family" });
    }, "");
  }, 120_000);
  afterAll(async () => {
    vi.unstubAllEnvs();
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  const pair = async () => {
    const secret = `device-key-${crypto.randomUUID()}`;
    const row = await prisma.device.create({
      data: { childId, platform: "android", model: "Synthetic", osVersion: "15", internalSecret: secret, clientFlavour: "full", pairedAt: new Date() },
    });
    return { id: row.id, secret };
  };
  beforeEach(async () => {
    Object.assign(hooks, { check: null, beforeAlert: null, afterAlert: null, push: null, checks: 0, pushes: [], deliveries: [] });
    familyId = (await prisma.family.create({ data: { name: "Upload test", region: "US", timezone: "UTC" } })).id;
    parentId = (await prisma.parent.create({
      data: { familyId, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
    })).id;
    childId = (await prisma.child.create({ data: { familyId, displayName: "Synthetic", birthYear: 2012 } })).id;
    await prisma.consentRecord.create({ data: { childId, parentId, method: "sms_plus", jurisdiction: "US" } });
    await prisma.ruleSet.create({ data: defaultRuleSetRow(childId) });
    device = await pair();
  });

  const post = (url: string, body: object, from = device) => {
    const raw = JSON.stringify(body);
    return app.inject({
      method: "POST", url, payload: raw,
      headers: { "content-type": "application/json", "x-device-id": from.id, "x-osra-client": "child-android/1.2.0+2504 (full)", ...signV2(from.secret, raw) },
    });
  };
  const item = (eventId: string | undefined, text = FLAGGED, over: object = {}, from = device) =>
    ({ childId, deviceId: from.id, app: "whatsapp", contact: "Test sender", text, source: "screen", eventId, ...over });
  const scan = (eventId: string | undefined, text = FLAGGED, over: object = {}, from = device) => post("/v1/social/scan", item(eventId, text, over, from), from);
  const batch = (...items: object[]) => post("/v1/social/scan", { items });
  const search = (eventId: string | undefined, query = "how to kill myself", over: object = {}, from = device) =>
    post("/v1/content/search-event", { childId, deviceId: from.id, engine: "google", query, eventId, ...over }, from);
  const id = () => crypto.randomUUID();
  const counts = async () => {
    const alerts = await prisma.alert.findMany({ where: { childId } });
    return {
      entries: await prisma.socialEvent.count({ where: { childId } }),
      alerts: alerts.length,
      counted: alerts.reduce((n, a) => n + Number((a.metadata as { flaggedCount?: number }).flaggedCount ?? 0), 0),
    };
  };
  const ONE = { entries: 1, alerts: 1, counted: 1 };
  /** Lets every open claim run out, as after a minute. */
  const minuteLater = () => prisma.uploadReceipt.updateMany({ data: { claimedAt: new Date(Date.now() - 61_000) } });
  const hold = () => {
    let release!: () => void;
    let started!: () => void;
    const waiting = new Promise<void>((r) => { started = r; });
    const gate = new Promise<void>((r) => { release = r; });
    return { waiting, release, hook: async () => { started(); await gate; } };
  };

  describe.each([["message", scan, HARMLESS, 200], ["search", search, "park opening hours", 201]] as const)("a %s", (kind, send, harmless, createdCode) => {
    const text = kind === "message" ? FLAGGED : "how to kill myself";

    it("is stored, checked and told once, and gets the same answer again", async () => {
      const event = id();
      const first = await send(event);
      expect(first.statusCode).toBe(createdCode);
      const answer = first.json();
      for (const same of [event, event.toUpperCase()]) {
        const again = await send(same);
        expect(again.statusCode).toBe(200);
        expect(again.json()).toMatchObject({ flagged: true, severity: answer.severity, concernTypes: answer.concernTypes });
      }
      expect(await counts()).toEqual(ONE);
      expect(hooks.checks).toBe(1);
      expect(hooks.pushes).toHaveLength(1);
    });

    it("that is harmless is checked once", async () => {
      const event = id();
      for (let i = 0; i < 3; i += 1) expect((await send(event, harmless)).json()).toMatchObject({ flagged: false, severity: "info", concernTypes: [] });
      expect(hooks.checks).toBe(1);
      expect((await counts()).entries).toBe(kind === "search" ? 1 : 0);
    });

    it("with an ID of its own counts, also with the same words; without an ID nothing changes", async () => {
      for (const event of [id(), id(), undefined, undefined, "not-an-id"]) expect((await send(event)).statusCode).toBe(createdCode);
      expect(await counts()).toEqual({ entries: 5, alerts: 1, counted: 5 });
      expect(await prisma.uploadReceipt.count({ where: { deviceId: device.id } })).toBe(2);
    });

    it("sent eight times at once is stored once, and nobody is told it was harmless", async () => {
      const event = id();
      const replies = await Promise.all(Array.from({ length: 8 }, () => send(event)));
      for (const r of replies) {
        expect([200, 201, 503]).toContain(r.statusCode);
        if (r.statusCode !== 503) expect(r.json().flagged).toBe(true);
        else expect(r.json()).toEqual({ error: "try_again" });
      }
      expect(replies.some((r) => r.statusCode !== 503)).toBe(true);
      expect(await counts()).toEqual(ONE);
      expect((await send(event)).json()).toMatchObject({ flagged: true });
      expect(await counts()).toEqual(ONE);
    });

    it("whose check is still running gets a 503, never an answer", async () => {
      const event = id();
      const first = hold();
      hooks.check = first.hook;
      const running = send(event);
      await first.waiting;
      const second = await send(event);
      expect([second.statusCode, second.json(), second.headers["retry-after"]]).toEqual([503, { error: "try_again" }, "30"]);
      first.release();
      expect((await running).statusCode).toBe(createdCode);
      expect(await counts()).toEqual(ONE);
    });

    it("is stored and told once when the first request finishes after a second one took over", async () => {
      const event = id();
      const first = hold();
      hooks.check = first.hook;
      const late = send(event);
      await first.waiting;
      await minuteLater();
      expect((await send(event)).statusCode).toBe(createdCode);
      first.release();
      expect((await late).statusCode).toBe(503);
      expect(await counts()).toEqual(ONE);
      expect(hooks.pushes).toHaveLength(1);
      expect((await send(event)).json()).toMatchObject({ flagged: true });
      expect(await counts()).toEqual(ONE);
    });

    it("whose first request is still telling the parent isn't told by a second one", async () => {
      const event = id();
      const first = hold();
      hooks.beforeAlert = first.hook;
      const running = send(event);
      await first.waiting;
      expect((await send(event)).statusCode).toBe(503);
      first.release();
      await running;
      expect(await counts()).toEqual(ONE);
      expect(hooks.pushes).toHaveLength(1);
    });

    it("gets a full minute for its alert, also after a slow check", async () => {
      const event = id();
      const first = hold();
      hooks.check = async () => { await minuteLater(); };
      hooks.beforeAlert = first.hook;
      const running = send(event);
      await first.waiting;
      expect((await send(event)).statusCode).toBe(503);
      first.release();
      await running;
      expect(await counts()).toEqual(ONE);
    });

    it("can be sent again at once when the check failed, and still counts once", async () => {
      const event = id();
      hooks.check = stop;
      expect((await send(event)).statusCode).toBe(503);
      expect(await prisma.uploadReceipt.count({ where: { deviceId: device.id } })).toBe(0);
      expect((await send(event)).statusCode).toBe(createdCode);
      expect(await counts()).toEqual(ONE);
    });

    it("whose alert failed after it was stored is told by the next attempt", async () => {
      const event = id();
      hooks.beforeAlert = stop;
      expect((await send(event)).statusCode).toBe(503);
      expect(await counts()).toEqual({ entries: 1, alerts: 0, counted: 0 });
      expect((await send(event)).json()).toMatchObject({ flagged: true });
      expect(await counts()).toEqual(ONE);
      expect(hooks.pushes).toHaveLength(1);
    });

    it("isn't counted twice when the server stopped between the alert and its mark, but is announced again", async () => {
      const event = id();
      hooks.afterAlert = stop;
      expect((await send(event)).statusCode).toBe(503);
      expect(await counts()).toEqual(ONE);
      expect((await send(event)).json()).toMatchObject({ flagged: true });
      expect((await send(event)).json()).toMatchObject({ flagged: true });
      expect(await counts()).toEqual(ONE);
      const [alert] = await prisma.alert.findMany({ where: { childId } });
      expect(hooks.pushes).toEqual([alert!.id, alert!.id]);
    });

    it("counted as one of forty isn't counted again, although the alert lists only 25", async () => {
      await send(id());
      const event = id();
      hooks.afterAlert = stop;
      expect((await send(event)).statusCode).toBe(503);
      for (let i = 0; i < 38; i += 1) await send(id());
      expect(await counts()).toEqual({ entries: 40, alerts: 1, counted: 40 });
      expect((await send(event)).json()).toMatchObject({ flagged: true });
      expect(await counts()).toEqual({ entries: 40, alerts: 1, counted: 40 });
    }, 30_000);

    it("needs consent for a repeat too", async () => {
      const event = id();
      await send(event);
      const revoked = await app.inject({ method: "POST", url: `/v1/family/children/${childId}/consent/revoke`, headers: authHeader(app, familyId, parentId) });
      expect(revoked.statusCode).toBe(200);
      const again = await send(event);
      expect(again.statusCode).toBe(428);
      expect(again.json()).not.toHaveProperty("flagged");
    });

    it("with an ID that belongs to other words is refused and gets no answer of the other one", async () => {
      const event = id();
      await send(event);
      const other = await send(event, harmless);
      expect([other.statusCode, other.json()]).toEqual([409, { error: "event_id_reused" }]);
      expect((await send(id(), harmless)).json()).toMatchObject({ flagged: false });
      expect((await counts()).counted).toBe(1);
    });

    it("from another phone with the same ID is its own upload", async () => {
      const other = await pair();
      const event = id();
      await send(event);
      expect((await send(event, text, {}, other)).statusCode).toBe(createdCode);
      expect((await counts()).entries).toBe(2);
    });

    it("leaves no words, sender, app or kind of concern in the receipt, and a deleted entry stays deleted", async () => {
      const event = id();
      await send(event);
      const receipt = await prisma.uploadReceipt.findFirstOrThrow({ where: { deviceId: device.id } });
      // Severity and concern types stand in the event only (security review).
      expect(Object.keys(receipt).sort()).toEqual(
        ["claimToken", "claimedAt", "createdAt", "deviceId", "eventId", "fingerprint", "flagged", "route", "socialEventId"],
      );
      const written = JSON.stringify(receipt).toLowerCase();
      for (const word of [text, "test sender", "whatsapp", "google", childId]) expect(written).not.toContain(word);
      await prisma.socialEvent.deleteMany({ where: { childId } });
      expect((await send(event)).json()).toMatchObject({ flagged: true, severity: "info", concernTypes: [] });
      expect((await counts()).entries).toBe(0);
    });
  });

  it("answers batches that overlap in another order, one entry per message", async () => {
    const [a, b, c] = [id(), id(), id()];
    const line = (event: string, n: string) => item(event, `${FLAGGED} ${n}`);
    expect((await batch(line(a, "a"), item(b, HARMLESS))).json().results.map((r: { flagged: boolean }) => r.flagged)).toEqual([true, false]);
    const second = (await batch(line(c, "c"), item(b, HARMLESS), line(a, "a"))).json().results;
    expect(second.map((r: { flagged: boolean }) => r.flagged)).toEqual([true, false, true]);
    expect(await counts()).toEqual({ entries: 2, alerts: 1, counted: 2 });
    expect(hooks.checks).toBe(3);
  });

  it("answers a batch with one unfinished message with a 503, and finishes it next time without a double", async () => {
    const [a, b] = [id(), id()];
    hooks.check = stop;
    const lines = [item(a, `${FLAGGED} a`), item(b, `${FLAGGED} b`)];
    const first = await batch(...lines);
    expect([first.statusCode, first.json()]).toEqual([503, { error: "try_again" }]);
    expect((await batch(...lines)).json().results).toHaveLength(2);
    expect(await counts()).toEqual({ entries: 2, alerts: 1, counted: 2 });
  });

  it("refuses a repeat after the parent switched the collection off", async () => {
    const event = id();
    await search(event);
    await prisma.ruleSet.update({ where: { childId }, data: { socialMonitoring: { web_search: false } } });
    expect((await search(event)).json()).toMatchObject({ collected: false, flagged: false });
  });

  it("keeps one entry when a message comes under a new ID and is recognised by its own time (#1981)", async () => {
    const own = { source: "notification", messageAt: Date.UTC(2026, 11, 25, 9, 12), messageIndex: 0 };
    const [a, b] = [id(), id()];
    await scan(a, FLAGGED, own);
    for (const event of [a, b, b]) expect((await scan(event, FLAGGED, own)).json()).toMatchObject({ flagged: true });
    const both = await Promise.all([id(), id(), id()].map((event) => scan(event, FLAGGED, { ...own, messageIndex: 1 })));
    for (const r of both) expect(r.statusCode).toBe(200);
    expect((await counts()).entries).toBe(2);
  });

  it("remembers the answer under the new ID as well, so a deleted entry stays deleted", async () => {
    const own = { source: "notification", messageAt: Date.UTC(2026, 11, 25, 9, 12), messageIndex: 0 };
    const event = id();
    hooks.beforeAlert = stop;
    expect((await scan(id(), FLAGGED, own)).statusCode).toBe(503);
    expect((await scan(event, FLAGGED, own)).json()).toMatchObject({ flagged: true });
    expect(await counts()).toEqual(ONE);
    await prisma.socialEvent.deleteMany({ where: { childId } });
    expect((await scan(event, FLAGGED, own)).json()).toMatchObject({ flagged: true });
    expect((await counts()).entries).toBe(0);
  });

  it("answers 503 when the receipt can't be written, so the phone keeps the item", async () => {
    await prisma.$executeRawUnsafe('ALTER TABLE "UploadReceipt" RENAME TO "UploadReceipt_away"');
    try {
      expect((await scan(id())).statusCode).toBe(503);
      expect((await search(id())).statusCode).toBe(503);
      expect((await scan(undefined)).statusCode).toBe(200);
    } finally {
      await prisma.$executeRawUnsafe('ALTER TABLE "UploadReceipt_away" RENAME TO "UploadReceipt"');
    }
    expect((await counts()).entries).toBe(1);
  });

  it("the alert of a repeated search has the time of the first attempt", async () => {
    const event = id();
    hooks.beforeAlert = stop;
    expect((await search(event, "how to kill myself", { capturedAgoMs: 3_600_000 })).statusCode).toBe(503);
    hooks.beforeAlert = async () => undefined;
    expect((await search(event, "how to kill myself", { capturedAgoMs: 3_660_000 })).statusCode).toBe(200);
    const row = await prisma.socialEvent.findFirstOrThrow({ where: { childId } });
    const alert = await prisma.alert.findFirstOrThrow({ where: { childId } });
    expect(row.capturedAt).not.toBeNull();
    expect((alert.metadata as Record<string, unknown>).newestMessage).toEqual({ at: row.capturedAt!.toISOString(), kind: "read" });
  });

  it("announces a search again only if it was to notify", async () => {
    const attempt = async (query: string) => {
      const event = id();
      hooks.afterAlert = stop;
      expect((await search(event, query)).statusCode).toBe(503);
      const before = hooks.pushes.length;
      const severity = (await search(event, query)).json().severity;
      return { severity, announced: hooks.pushes.length - before };
    };
    expect(await attempt(WARNING_SEARCH)).toEqual({ severity: "warning", announced: 1 });
    expect(await attempt(`${WARNING_SEARCH} now`)).toEqual({ severity: "warning", announced: 0 });
    expect(await attempt("how to kill myself")).toEqual({ severity: "critical", announced: 1 });
    expect(await attempt("ways to die")).toEqual({ severity: "critical", announced: 0 });
  });

  /** ADR-0091: three different messages of one person notify at once, the fourth waits, the same words again do neither. */
  describe("and three notifications per person", () => {
    const line = (n: number) => `you are such a loser, number ${"abcdefgh"[n]}`;
    const cards = async () => (await prisma.alert.findMany({ where: { childId }, orderBy: { createdAt: "asc" } }))
      .map((alert) => alert.metadata as Record<string, unknown>);
    /** The server stops at this point of the first attempt; the phone sends the same upload again. */
    const again = async (at: "push" | "afterAlert", text: string, over: object = {}) => {
      const event = id();
      hooks[at] = stop;
      expect((await scan(event, text, over)).statusCode).toBe(503);
      const before = { counts: await counts(), cards: await cards(), pushes: hooks.pushes.length };
      expect((await scan(event, text, over)).json()).toMatchObject({ flagged: true, severity: "warning" });
      return { before, announced: hooks.pushes.length - before.pushes };
    };

    it("counts a second read of the same words once, also when the server stopped before the mark", async () => {
      await scan(id(), line(0));
      const { announced } = await again("afterAlert", line(0));
      expect(await counts()).toEqual({ entries: 2, alerts: 1, counted: 2 });
      expect(announced).toBe(0);
    });

    it("a repeated upload takes none of the three places", async () => {
      const { before } = await again("afterAlert", line(0));
      expect((await cards())[0]).toMatchObject({ noticesLeft: 2, pushDeliveryId: before.cards[0]!.pushDeliveryId });
      const pushes = hooks.pushes.length;
      await scan(id(), line(1));
      await scan(id(), line(2));
      expect(hooks.pushes).toHaveLength(pushes + 2);
      await scan(id(), line(3));
      expect(hooks.pushes).toHaveLength(pushes + 2);
      expect(await cards()).toEqual([expect.objectContaining({ flaggedCount: 4, pushedCount: 3, noticesLeft: 0, summaryPending: true })]);
    });

    it("the second message is announced by the next attempt when the server stopped before its notification", async () => {
      await scan(id(), line(0));
      const { before, announced } = await again("push", line(1));
      expect(before.cards[0]).toMatchObject({ flaggedCount: 2, pushedCount: 2, summaryPending: false });
      expect(announced).toBe(1);
      // The same delivery, so a phone that did get it shows nothing new.
      expect(await cards()).toEqual(before.cards);
    });

    it("a message that waits for the summary still waits", async () => {
      for (const n of [0, 1, 2]) await scan(id(), line(n));
      const { before, announced } = await again("afterAlert", line(3));
      expect(before.cards[0]).toMatchObject({ flaggedCount: 4, pushedCount: 3, summaryPending: true });
      expect(announced).toBe(0);
      expect(await cards()).toEqual(before.cards);
    });

    it("a late notification keeps its own delivery when newer messages came first (review of #2245)", async () => {
      await scan(id(), line(0));
      const late = id();
      hooks.push = stop;
      expect((await scan(late, line(1))).statusCode).toBe(503);
      await scan(id(), line(2));
      expect(hooks.deliveries.map((d) => d.seq)).toEqual([1, 3]);
      await scan(late, line(1));
      expect(hooks.deliveries.map((d) => d.seq)).toEqual([1, 3, 2]);
      // The identity the parent app finds in the history of the card.
      const history = (await cards())[0]!.pushDeliveries as Array<{ id: string; seq: number }>;
      expect(hooks.deliveries[2]!.id).toBe(history.find((d) => d.seq === 2)!.id);
      expect(await counts()).toEqual({ entries: 3, alerts: 1, counted: 3 });
    });

    it("the message that opened the card is announced as such, also when a second one came first", async () => {
      const first = id();
      hooks.afterAlert = stop;
      expect((await scan(first, line(0))).statusCode).toBe(503);
      await scan(id(), line(1));
      await scan(first, line(0));
      expect(hooks.deliveries.map((d) => d.seq)).toEqual([1, 2, 1]);
      expect(hooks.deliveries[2]).toEqual(hooks.deliveries[0]);
    });

    it("the card keeps the last twenty notices, IDs only", () => {
      let metadata: Record<string, unknown> = {};
      for (let n = 1; n <= 21; n += 1) metadata = { ...addEventNotices(metadata, [`e${n}`, undefined], { pushDeliveryId: `d${n}`, pushDeliverySeq: n }) };
      const kept = metadata.eventNotices as object[];
      expect(kept).toHaveLength(20);
      expect(kept[0]).toEqual({ eventId: "e2", pushDeliveryId: "d2", pushDeliverySeq: 2 });
      expect(addEventNotices(metadata, [undefined])).toEqual({});
    });

    it("a critical message that waits for no summary is announced with its own delivery", async () => {
      for (const n of [0, 1, 2, 3]) await scan(id(), line(n));
      const event = id();
      hooks.push = stop;
      expect((await scan(event)).statusCode).toBe(503);
      expect(hooks.deliveries.map((d) => d.seq)).toEqual([1, 2, 3]);
      await scan(event);
      expect(hooks.deliveries.map((d) => d.seq)).toEqual([1, 2, 3, 4]);
    });

    it("the same words on a card of their own still notify nobody", async () => {
      await scan(id(), line(0), { contact: "" });
      const { before, announced } = await again("afterAlert", line(0), { contact: "Ali" });
      expect(before.cards).toHaveLength(2);
      expect(before.cards[1]).toMatchObject({ pushDeliverySeq: 0, pushedCount: 1 });
      expect(announced).toBe(0);
    });
  });

  it("deletes receipts after eight days, and with the phone", async () => {
    expect(UPLOAD_RECEIPT_RETENTION_MS).toBe(8 * 86_400_000);
    const now = new Date();
    for (const [n, age] of [UPLOAD_RECEIPT_RETENTION_MS - 60_000, UPLOAD_RECEIPT_RETENTION_MS + 60_000, UPLOAD_RECEIPT_RETENTION_MS + 120_000].entries()) {
      await scan(id(), `${HARMLESS} ${n}`);
      const newest = await prisma.uploadReceipt.findFirstOrThrow({ where: { deviceId: device.id }, orderBy: { claimedAt: "desc" } });
      await prisma.uploadReceipt.updateMany({ where: { eventId: newest.eventId }, data: { createdAt: new Date(now.getTime() - age), claimedAt: new Date(0) } });
    }
    expect(await purgeUploadReceipts(now, 1)).toBe(2);
    expect(await prisma.uploadReceipt.count({ where: { deviceId: device.id } })).toBe(1);
    await prisma.device.delete({ where: { id: device.id } });
    expect(await prisma.uploadReceipt.count({ where: { deviceId: device.id } })).toBe(0);
  });
});
