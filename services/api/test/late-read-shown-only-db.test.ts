import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp } from "./helpers.js";

/**
 * ADR-0096 (#1430): a chat that is opened late. The phone may have read this line of an open
 * chat before. The line goes into the first alert without a notification, but only when the server
 * finds that alert itself. Through the real route, on real PostgreSQL. Made-up words only.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "late_read_1430";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The late read tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (target) target.searchParams.set("schema", SCHEMA);
// Every row here runs in a session that is not in UTC, as docs/TESTING.md asks for: a lookup that compares a column without a
// zone with a bare instant then misses the alert (Codex on #2557).
if (target) target.searchParams.set("options", "-c TimeZone=Asia/Dubai");
const schemaUrl = target?.toString() ?? "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
const store = vi.hoisted(() => new Map<string, { value: string; until: number }>());
vi.mock("../src/redis.js", () => {
  const read = (key: string) => {
    const entry = store.get(key);
    return entry && entry.until > Date.now() ? entry.value : null;
  };
  const write = (key: string, value: string, seconds: number) => {
    store.set(key, { value, until: Date.now() + seconds * 1000 });
  };
  return {
    getRedis: () => ({
      get: async (key: string) => read(key),
      set: async (key: string, value: string, _ex: string, seconds: number, mode?: string) => {
        if ((mode === "NX" && read(key) !== null) || (mode === "XX" && read(key) === null)) return null;
        write(key, value, seconds);
        return "OK";
      },
      del: async (key: string) => (store.delete(key) ? 1 : 0),
      eval: async (script: string, _keys: number, key: string, ...args: string[]) => {
        if (script.includes("LRANGE")) { write(key, args[1]!, Number(args[2])); return []; }
        if (script.includes("'DEL'")) return read(key) === args[0] && store.delete(key) ? 1 : 0;
        return 1;
      },
      lrange: async () => [],
      publish: async () => 1,
    }),
    publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
    setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
  };
});

const { prisma } = await import("../src/db.js");
const { signV2 } = await import("../src/lib/internalAuth.js");
const { socialRoutes } = await import("../src/routes/social.js");
const { runSocialAlertSummarySweep } = await import("../src/jobs/socialAlertSummary.js");
const { mayBeOlder, showLateRead } = await import("../src/lib/socialAlertWindow.js");
const { setPushProviders } = await import("../src/lib/push/notify.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;

const HOUR = 60 * 60_000;
const INSULT = "you are a loser";
const DANGER = "seriously you should kill yourself";

describeDatabase("a chat that is opened late is shown, and doesn't notify again (ADR-0096)", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let childId: string;
  let device: { id: string; secret: string };
  let pushes = 0;

  const send = async (over: Record<string, unknown> = {}) => {
    const item = {
      childId, deviceId: device.id, app: "whatsapp", contact: "Lina", contactUncertain: false, text: INSULT, source: "screen", ...over,
    };
    const raw = JSON.stringify({ items: [item] });
    const before = pushes;
    const res = await app.inject({
      method: "POST", url: "/v1/social/scan", payload: raw,
      headers: {
        "content-type": "application/json", "x-device-id": device.id,
        "x-osra-client": "child-android/1.2.0+2510 (full)", ...signV2(device.secret, raw),
      },
    });
    expect(res.statusCode, res.body).toBe(200);
    return { answer: res.json().results[0], notified: pushes - before };
  };
  /** The first copy, read from the notification, told [hoursAgo]. The ten minutes and what Redis knew are long over. */
  const told = async (hoursAgo = 5, over: Record<string, unknown> = {}) => {
    const first = await send({ source: "notification", contactUncertain: true, ...over });
    expect(first.notified).toBe(1);
    await agePast(hoursAgo);
  };
  const agePast = async (hours: number) => {
    const back = `${hours * 3600} seconds`;
    await prisma.$executeRawUnsafe(`UPDATE "SocialEvent" SET "createdAt" = "createdAt" - interval '${back}', "capturedAt" = "capturedAt" - interval '${back}'`);
    for (const alert of await prisma.alert.findMany()) {
      const m = alert.metadata as Record<string, unknown>;
      const shift = (value: unknown) => new Date(Date.parse(String(value)) - hours * HOUR).toISOString();
      await prisma.alert.update({
        where: { id: alert.id },
        data: {
          createdAt: new Date(alert.createdAt.getTime() - hours * HOUR),
          lastActivityAt: new Date(alert.lastActivityAt.getTime() - hours * HOUR),
          metadata: { ...m, latestAt: shift(m.latestAt), windowStartedAt: shift(m.windowStartedAt), windowEndsAt: shift(m.windowEndsAt) },
        },
      });
    }
    store.clear();
  };
  const alerts = () => prisma.alert.findMany({ where: { childId }, orderBy: { createdAt: "asc" } });
  const meta = (alert: { metadata: unknown }) => alert.metadata as Record<string, unknown>;

  beforeAll(async () => {
    vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
    vi.stubEnv("INTERNAL_HMAC_SECRET", "late-read-test");
    vi.stubEnv("AI_ENGINE_URL", "");
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
      shell: process.platform === "win32",
      maxBuffer: 4 * 1024 * 1024,
    });
    app = await buildApp(socialRoutes, "/v1/social");
  }, 120_000);

  afterAll(async () => {
    setPushProviders(null);
    await app?.close();
    vi.unstubAllEnvs();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  beforeEach(async () => {
    await prisma.alert.deleteMany();
    await prisma.socialEvent.deleteMany();
    store.clear();
    const family = await prisma.family.create({ data: { name: "Late read test", region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" } });
    const owner = await prisma.parent.create({
      data: { familyId: family.id, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
    });
    await prisma.parentPushToken.create({ data: { parentId: owner.id, token: crypto.randomUUID(), platform: "android" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic", birthYear: 2015 } });
    childId = child.id;
    await prisma.consentRecord.create({ data: { childId, parentId: owner.id, method: "sms_plus", jurisdiction: "OTHER" } });
    await prisma.ruleSet.create({ data: { childId, blockedCategories: [], allowedDomains: [], blockedDomains: [] } });
    const secret = `device-key-${crypto.randomUUID()}`;
    const row = await prisma.device.create({ data: { childId, platform: "android", model: "Synthetic", osVersion: "13", internalSecret: secret, clientFlavour: "full" } });
    device = { id: row.id, secret };
    pushes = 0;
    setPushProviders([{ platform: "android", send: async () => { pushes += 1; return { ok: true }; } }]);
  });

  it("runs in a session that is not in UTC", async () => {
    // Mutant: the bound without `AT TIME ZONE 'UTC'`. This row keeps the others from passing in UTC unseen.
    expect(await prisma.$queryRaw`SHOW timezone`).toEqual([{ TimeZone: "Asia/Dubai" }]);
  });

  it("puts the line into the first alert, unread and without a notification or a summary", async () => {
    await told();
    const [first] = await alerts();
    await prisma.alert.update({ where: { id: first!.id }, data: { acknowledged: true, metadata: { ...meta(first!), reviewedFlaggedCount: 1 } } });
    const late = await send({ maybeReadWithinMs: 48 * HOUR });
    expect(late).toEqual({ answer: { ok: true, flagged: true, severity: "warning", concernTypes: ["cyberbullying"], shownOnly: true }, notified: 0 });
    const [alert, ...others] = await alerts();
    expect(others).toEqual([]);
    const lines = await prisma.socialEvent.findMany({ where: { childId }, orderBy: { createdAt: "asc" } });
    expect(lines).toHaveLength(2);
    expect(alert).toMatchObject({ id: first!.id, acknowledged: false, attemptCount: 2 });
    expect(meta(alert!)).toMatchObject({
      flaggedCount: 2, pushedCount: 2, summaryPending: false,
      sourceEventIds: lines.map((l) => l.id), maybeRepeatEventIds: [lines[1]!.id],
      windowEndsAt: meta(first!).windowEndsAt, pushDeliverySeq: 1,
    });
    expect(alert!.lastActivityAt.getTime()).toBeGreaterThan(Date.now() - 60_000);
    await runSocialAlertSummarySweep(new Date(Date.now() + HOUR));
    expect(pushes).toBe(1);
  });

  it("leaves a new message of that person to notify as always, right after the line", async () => {
    // Mutant: the old alert takes over the person's ten minutes.
    await told();
    await send({ maybeReadWithinMs: 48 * HOUR });
    expect((await send({ text: "nobody likes you" })).notified).toBe(1);
    expect(await alerts()).toHaveLength(2);
  });

  it("keeps the ten minutes that run now, when the line belongs to an older alert", async () => {
    // Mutant: reading the person's places for the old alert moves its end and points the ten minutes at it.
    await told(5, { contactUncertain: false });
    const [before] = await alerts();
    expect((await send({ text: "nobody likes you" })).notified).toBe(1);
    expect((await send({ maybeReadWithinMs: 48 * HOUR })).notified).toBe(0);
    expect((await send({ text: "you are worthless" })).notified).toBe(1);
    const [old, current] = await alerts();
    expect(meta(old!)).toMatchObject({ flaggedCount: 2, windowEndsAt: meta(before!).windowEndsAt });
    expect(meta(current!).flaggedCount).toBe(2);
  });

  it.each<[string, Record<string, unknown>, number]>([
    ["an older phone, or a phone that knows it is new", {}, 5],
    ["a limit that isn't a number", { maybeReadWithinMs: "yes" }, 5],
    ["other words", { text: "everyone hates you" }, 5],
    ["another person", { contact: "Omar" }, 5],
    ["no name", { contact: "" }, 5],
    ["another app", { app: "telegram" }, 5],
    ["the second copy of the app", { secondCopy: true }, 5],
    ["a line from a notification", { source: "notification", contactUncertain: true }, 5],
    ["more than 48 hours", { maybeReadWithinMs: 72 * HOUR }, 49],
    ["it arrived after the first message, because the chat was read without it since", { maybeReadWithinMs: 4 * HOUR }, 5],
  ])("notifies: %s", async (label, over, hours) => {
    await told(hours);
    const marked = label.startsWith("an older phone") ? over : { maybeReadWithinMs: 48 * HOUR, ...over };
    const late = await send(marked);
    expect(late.notified).toBe(1);
    expect(late.answer.shownOnly).toBeUndefined();
  });

  it("is only shown when the phone last read the chat before the first message", async () => {
    // Mutant: any time the phone sends counts as a new message.
    await told();
    expect((await send({ maybeReadWithinMs: 6 * HOUR })).notified).toBe(0);
  });

  it("is only shown when the chat was read just now", async () => {
    // Mutant: 0 counts as no answer.
    await told(0);
    expect((await send({ maybeReadWithinMs: 0 })).answer.shownOnly).toBe(true);
  });

  it("notifies when neither message has a name, because they may be from two people", async () => {
    await told(5, { contact: "" });
    expect((await send({ contact: "", maybeReadWithinMs: 48 * HOUR })).notified).toBe(1);
  });

  it.each([
    ["inbound", "outbound", 1], ["outbound", "inbound", 1], ["inbound", "inbound", 0], ["inbound", undefined, 0], [undefined, "outbound", 0],
  ])("who wrote it (Ahmed): first %s, then %s, notifies %i times", async (first, then, notified) => {
    // Mutants: the direction isn't compared; an unknown direction counts as another one.
    await told(5, { direction: first });
    expect((await send({ direction: then, maybeReadWithinMs: 48 * HOUR })).notified).toBe(notified);
  });

  it.each([
    ["the notification names the person and the open chat the group, so it notifies again", "Sara", 1],
    ["both name only the group, so two people with the same words count as one", "Family", 0],
  ])("a group: %s", async (_label, firstName, notified) => {
    await told(5, { contact: firstName });
    expect((await send({ contact: "Family", maybeReadWithinMs: 48 * HOUR })).notified).toBe(notified);
  });

  it("notifies when the first alert is gone, and when the first message never had one", async () => {
    // Mutant: the phone's word, or the stored message alone, is enough.
    await told();
    await prisma.alert.deleteMany();
    expect((await send({ maybeReadWithinMs: 48 * HOUR })).notified).toBe(1);
  });

  it("notifies when it is more serious than the first time", async () => {
    await told();
    await prisma.socialEvent.updateMany({ data: { severity: "info" } });
    expect((await send({ maybeReadWithinMs: 48 * HOUR })).notified).toBe(1);
  });

  it("danger to life stays silent only while the first alert is unread", async () => {
    await told(5, { text: DANGER });
    expect((await send({ text: DANGER, maybeReadWithinMs: 48 * HOUR })).notified).toBe(0);
    await prisma.alert.updateMany({ data: { acknowledged: true } });
    expect((await send({ text: DANGER, maybeReadWithinMs: 48 * HOUR })).notified).toBe(1);
  });

  it("a line that was only shown counts for nothing by itself", async () => {
    // Mutant: a shown line starts another 48 hours.
    await told(40);
    expect((await send({ maybeReadWithinMs: 48 * HOUR })).notified).toBe(0);
    await agePast(20);
    expect((await send({ maybeReadWithinMs: 48 * HOUR })).notified).toBe(1);
  });

  describe("what counts is when a message was read (Codex, osra-security#201 8088231330)", () => {
    it("a first message that waited on the phone is as old as its reading", async () => {
      // Read at 10:00, sent at 10:30. The chat was read without the new line at 10:15, so the line of 11:00 is new.
      // Mutant: comparing with the time the row was stored.
      await send({ source: "notification", contactUncertain: true, capturedAgoMs: 0.5 * HOUR });
      await agePast(0.5);
      expect((await send({ capturedAgoMs: 0, maybeReadWithinMs: 0.75 * HOUR })).notified).toBe(1);
      const lines = await prisma.socialEvent.findMany({ where: { childId }, orderBy: { createdAt: "asc" } });
      const ago = lines.map((l) => Math.round((Date.now() - l.capturedAt!.getTime()) / 60_000));
      expect(ago).toEqual([60, 0]);
    });

    it("a line that waited itself is compared with the 48 hours before it was read", async () => {
      // Mutant: the 48 hours count from the arrival.
      await told(72, { capturedAgoMs: 0 });
      expect((await send({ capturedAgoMs: 70 * HOUR, maybeReadWithinMs: 118 * HOUR })).notified).toBe(0);
    });

    it("a message that was read later can't be the one read before (Codex, 8088453817)", async () => {
      // The chat was read 70 hours ago and arrives now. The only other message was read an hour ago.
      // Mutant: no bound on this side.
      await told(1, { capturedAgoMs: 0 });
      expect((await send({ capturedAgoMs: 70 * HOUR, maybeReadWithinMs: 118 * HOUR })).notified).toBe(1);
    });

    it.each([
      [-HOUR - 60_000, true], [-HOUR - 60_001, false], [60_000, true], [60_001, false],
    ])("the tolerance is one minute on both sides: the other message was read %i ms after this line", async (after, found) => {
      await told(0.5);
      const now = new Date();
      const [first] = await prisma.socialEvent.findMany({ where: { childId } });
      await prisma.socialEvent.update({ where: { id: first!.id }, data: { capturedAt: new Date(now.getTime() + after) } });
      expect(await showLateRead({
        childId, familyId: (await prisma.child.findUniqueOrThrow({ where: { id: childId } })).familyId, sourceEventId: "late", appName: "whatsapp",
        contact: "Lina", templateHash: first!.templateHash, capturedAt: now, maybeReadWithinMs: HOUR, severity: "warning", concernTypes: [], now,
      })).toBe(found);
    });
  });

  describe("the alert knows when its newest message was written", () => {
    const newest = async () => {
      const [alert, ...more] = await prisma.alert.findMany();
      expect(more).toHaveLength(0);
      const m = (alert!.metadata as Record<string, any>).newestMessage;
      return m ? [m.kind, Math.round((Date.now() - Date.parse(m.at)) / 60_000)] : m;
    };
    const two = `${INSULT}, everyone says so`;
    const note = { source: "notification", contactUncertain: true };

    it("written, when the app gave the time, and read otherwise", async () => {
      await send({ ...note, capturedAgoMs: 0.5 * HOUR });
      expect(await newest()).toEqual(["read", 30]);
      await send({ ...note, text: two, capturedAgoMs: 0, messageAt: Date.now() - 0.1 * HOUR });
      expect(await newest()).toEqual(["written", 6]);
    });

    it("an old message that arrives late doesn't take its place", async () => {
      // Mutant: the last to arrive wins.
      await send({ ...note, capturedAgoMs: 0 });
      await send({ ...note, text: two, capturedAgoMs: 3 * HOUR });
      expect(await newest()).toEqual(["read", 0]);
    });

    it("nothing is said when one message has no time", async () => {
      // Mutants: the known one stays; a time appears for an alert that began without one.
      await send({ ...note, capturedAgoMs: 0.5 * HOUR });
      await send({ ...note, text: two });
      expect(await newest()).toBeNull();
      await prisma.alert.deleteMany();
      store.clear();
      await send(note);
      await send({ ...note, text: two, capturedAgoMs: 0 });
      expect(await newest()).toBeUndefined();
    });

    it("a line that was perhaps read before doesn't make the alert newer", async () => {
      await told(3, { capturedAgoMs: 0 });
      const before = (await prisma.alert.findFirstOrThrow()).metadata as Record<string, any>;
      expect((await send({ capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR })).notified).toBe(0);
      const after = (await prisma.alert.findFirstOrThrow()).metadata as Record<string, any>;
      expect(after.maybeRepeatEventIds).toHaveLength(1);
      expect(after.newestMessage).toEqual(before.newestMessage);
    });
  });

  describe("the alert names the messages that may be older than their reading", () => {
    const older = async () => {
      const [alert, ...more] = await alerts();
      expect(more).toEqual([]);
      const events = await prisma.socialEvent.findMany({ where: { childId } });
      const ids = (meta(alert!).maybeOlderEventIds ?? []) as string[];
      return { ids, words: ids.map((id) => events.find((e) => e.id === id)!.templateHash) };
    };
    const hashOf = async (at: number) =>
      (await prisma.socialEvent.findMany({ where: { childId }, orderBy: { createdAt: "asc" } }))[at]!.templateHash;
    const two = `${INSULT}, everyone says so`;

    it("a line of an old chat, and not the next one that arrives while the chat is open", async () => {
      // Mutants: every line of an open chat; only the first message of an alert; the whole alert.
      await send({ capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR });
      await send({ text: two, capturedAgoMs: 0, maybeReadWithinMs: 5_000 });
      expect((await older()).words).toEqual([await hashOf(0)]);
    });

    it("an old line that joins the alert of a new one", async () => {
      // Mutant: the list is written only when the alert is made.
      await send({ capturedAgoMs: 0, maybeReadWithinMs: 5_000 });
      await send({ text: two, capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR });
      expect((await older()).words).toEqual([await hashOf(1)]);
    });

    it("two old lines are both named", async () => {
      // Mutant: the last one replaces the list.
      await send({ capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR });
      await send({ text: two, capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR });
      expect((await older()).ids).toHaveLength(2);
    });

    it("a line that is only shown is named too", async () => {
      await told(3, { capturedAgoMs: 0 });
      expect((await send({ capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR })).notified).toBe(0);
      expect((await older()).ids).toEqual(meta((await alerts())[0]!).maybeRepeatEventIds);
    });

    it("the same upload again names it once", async () => {
      const line = { eventId: crypto.randomUUID(), capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR };
      await send(line);
      await send(line);
      expect((await older()).ids).toHaveLength(1);
    });

    // Codex on #2657: a long alert keeps its first line and the newest 24.
    describe("an alert that is full", () => {
      const full = async (olderOf: (ids: string[]) => string[]) => {
        await send({ capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR });
        const [alert] = await alerts();
        const ids = [meta(alert!).primarySocialEventId as string, ...Array.from({ length: 24 }, () => crypto.randomUUID())];
        await prisma.alert.update({
          where: { id: alert!.id },
          data: { metadata: { ...meta(alert!), sourceEventIds: ids, maybeOlderEventIds: olderOf(ids) } as object },
        });
        return ids;
      };

      it("keeps the mark of its first line when one more old line comes", async () => {
        // Mutant: the list is cut by itself, to the newest 25.
        const ids = await full((all) => all);
        await send({ text: two, capturedAgoMs: 0, maybeReadWithinMs: 48 * HOUR });
        const m = meta((await alerts())[0]!);
        expect(m.sourceEventIds).toHaveLength(25);
        expect(m.maybeOlderEventIds).toEqual(m.sourceEventIds);
        expect(m.maybeOlderEventIds).toContain(ids[0]);
      });

      it("drops the mark of a line that leaves it, also when the new line needs none", async () => {
        // Mutant: the list is only written when a line is added to it.
        const ids = await full((all) => [all[1]!]);
        await send({ text: two, capturedAgoMs: 0, maybeReadWithinMs: 5_000 });
        const m = meta((await alerts())[0]!);
        expect(m.sourceEventIds).not.toContain(ids[1]);
        expect(m.maybeOlderEventIds).toEqual([]);
      });
    });

    it("a notification, and a phone that sends no time of reading, name nothing", async () => {
      await send({ source: "notification", contactUncertain: true, capturedAgoMs: 0 });
      await send({ text: two });
      expect(meta((await alerts())[0]!)).not.toHaveProperty("maybeOlderEventIds");
    });
  });

  // Codex's pair (osra-security#201 8088066776). The phone sends the same for both, so the rule can't tell them apart:
  // Karim chose "only show it". What the parent then sees is written down here.
  it.each([
    ["the line of ten o'clock again", 1],
    ["a second line with the same words, never seen as a notification", 1],
  ])("after a restart of the app: %s", async (_label, hours) => {
    await told(hours);
    await prisma.alert.updateMany({ data: { acknowledged: true } });
    expect((await send({ maybeReadWithinMs: 48 * HOUR })).notified).toBe(0);
    const [alert, ...others] = await alerts();
    expect(others).toEqual([]);
    // Ahmed's condition: it isn't silent for ever. The alert is unread again and carries the time of this line.
    expect(alert).toMatchObject({ acknowledged: false, attemptCount: 2 });
    expect(alert!.lastActivityAt.getTime()).toBeGreaterThan(Date.now() - 60_000);
    expect(meta(alert!).maybeRepeatEventIds).toHaveLength(1);
  });

  it("two identical lines together: both are in the alert, none notifies", async () => {
    await told();
    await send({ maybeReadWithinMs: 48 * HOUR, eventId: crypto.randomUUID() });
    expect((await send({ maybeReadWithinMs: 48 * HOUR, eventId: crypto.randomUUID() })).notified).toBe(0);
    const [alert] = await alerts();
    expect(meta(alert!).flaggedCount).toBe(3);
    expect(meta(alert!).maybeRepeatEventIds).toHaveLength(2);
  });

  it("the same upload again adds nothing", async () => {
    await told();
    const eventId = crypto.randomUUID();
    await send({ maybeReadWithinMs: 48 * HOUR, eventId });
    expect((await send({ maybeReadWithinMs: 48 * HOUR, eventId })).notified).toBe(0);
    expect(meta((await alerts())[0]!).flaggedCount).toBe(2);
  });

  describe("the other apps: a told notification stands for one line of the open chat (§8, #2549)", () => {
    const tg = { app: "telegram", contactUncertain: true };
    const line = (over: Record<string, unknown> = {}) => send({ ...tg, ...over });
    const marks = async () => (await prisma.socialEvent.findMany({ where: { childId }, orderBy: { createdAt: "asc" } }))
      .map((e) => [e.noticeDeviceId !== null, e.noticeUsedById !== null]);
    const pair = async (forChild = childId) => {
      const secret = `device-key-${crypto.randomUUID()}`;
      const row = await prisma.device.create({ data: { childId: forChild, platform: "android", model: "Synthetic", osVersion: "13", internalSecret: secret, clientFlavour: "full" } });
      return { id: row.id, secret };
    };

    it("shows the line once, in the first alert, and the same words after that notify", async () => {
      // Mutants: the mark is never used up; the line isn't put into the alert.
      await told(32 / 60, tg);
      const late = await line();
      expect(late.notified).toBe(0);
      expect(late.answer.shownOnly).toBe(true);
      const [alert, ...others] = await alerts();
      expect(others).toEqual([]);
      expect(meta(alert!).maybeRepeatEventIds).toHaveLength(1);
      expect(await marks()).toEqual([[true, true], [false, false]]);
      await agePast(1);
      expect((await line()).notified).toBe(1);
    });

    describe("a phone's number for the age of the line changes nothing here (osra-security#283)", () => {
      // Mutant: the number is asked first, and the app after it.
      const hint = { maybeReadWithinMs: 48 * HOUR };

      it("uses the mark as without it", async () => {
        await told(2, tg);
        expect((await line(hint)).notified).toBe(0);
        expect(await marks()).toEqual([[true, true], [false, false]]);
        expect((await line(hint)).notified).toBe(1);
      });

      it("another phone of the same child notifies", async () => {
        await told(1, tg);
        device = await pair();
        expect((await line(hint)).notified).toBe(1);
      });

      it.each(["", "Unknown", "Unknown sender", "[phone]", "Telegram"])("the name %j notifies", async (contact) => {
        await told(1, { ...tg, contact });
        expect((await line({ ...hint, contact })).notified).toBe(1);
      });

      it.each([" WhatsApp ", "WHATSAPP"])("%j is WhatsApp, with its own rule", async (app) => {
        await told(2, { app });
        expect((await send({ app })).notified).toBe(1);
        expect((await send({ app, ...hint })).notified).toBe(0);
      });
    });

    it("the same words by a new notification always notify, and leave a mark of their own", async () => {
      await told(1, tg);
      expect((await line({ source: "notification" })).notified).toBe(1);
      expect(await marks()).toEqual([[true, false], [true, false]]);
    });

    it.each<[string, Record<string, unknown>, Record<string, unknown>]>([
      ["another name", {}, { contact: "Omar" }],
      ["the same name in other letters", {}, { contact: "LINA" }],
      ["another app", {}, { app: "instagram" }],
      ["the second copy of the app", {}, { secondCopy: true }],
      ["other words", {}, { text: "everyone hates you" }],
      ["no name on both sides", { contact: "" }, { contact: "" }],
      ["unknown on both sides", { contact: "Unknown" }, { contact: "Unknown" }],
      ["a hidden number on both sides", { contact: "[phone]" }, { contact: "[phone]" }],
      ["the app's own name on both sides", { contact: "Telegram" }, { contact: "Telegram" }],
      ["the child wrote the line", {}, { direction: "outbound" }],
      ["the child wrote the line, and the first writer is known", { direction: "inbound" }, { direction: "outbound" }],
      ["the line didn't come from the screen", {}, { source: undefined }],
    ])("notifies, and the mark stays: %s", async (_label, first, second) => {
      await told(1, { ...tg, ...first });
      const before = await marks();
      const late = await line({ ...first, ...second });
      expect(late.notified).toBe(1);
      expect(late.answer.shownOnly).toBeUndefined();
      expect((await marks())[0]).toEqual(before[0]);
      expect((await marks())[0]![1]).toBe(false);
    });

    it.each([[undefined, undefined], ["inbound", undefined], [undefined, "inbound"], ["inbound", "inbound"]])(
      "who wrote it: first %s, then %s, is only shown", async (first, then) => {
        await told(1, { ...tg, direction: first });
        expect((await line({ direction: then })).notified).toBe(0);
      });

    it("48 hours, and not a minute from the storing of the first one", async () => {
      await told(47, tg);
      expect((await line()).notified).toBe(0);
      await prisma.alert.deleteMany();
      await prisma.socialEvent.deleteMany();
      await told(49, tg);
      expect((await line()).notified).toBe(1);
    });

    it("a line written after the message was read is a new one", async () => {
      await told(2, { ...tg, capturedAgoMs: 0 });
      expect((await line({ messageAt: Date.now() - HOUR })).notified).toBe(1);
      expect((await line({ messageAt: Date.now() - 2.5 * HOUR })).answer.shownOnly).toBe(true);
    });

    it("a line written after the message was written is a new one, also when the message was read later than both", async () => {
      await told(2, { ...tg, capturedAgoMs: 0, messageAt: Date.now() - 60_000 });
      await prisma.socialEvent.updateMany({ data: { writtenAt: new Date(Date.now() - 4 * HOUR) } });
      expect((await line({ messageAt: Date.now() - 3 * HOUR })).notified).toBe(1);
      expect((await line({ messageAt: Date.now() - 4 * HOUR - 1000 })).answer.shownOnly).toBe(true);
    });

    it("another phone of the same child doesn't use it", async () => {
      // Mutant: the mark belongs to the child.
      await told(1, tg);
      device = await pair();
      expect((await line()).notified).toBe(1);
      expect((await marks())[0]).toEqual([true, false]);
    });

    it("removed and paired again: the mark is gone with the old pairing", async () => {
      await told(1, tg);
      await prisma.device.delete({ where: { id: device.id } });
      expect(await marks()).toEqual([[false, false]]);
      device = await pair();
      expect((await line()).notified).toBe(1);
    });

    it("notifies when the first alert is gone", async () => {
      await told(1, tg);
      await prisma.alert.deleteMany();
      expect((await line()).notified).toBe(1);
      expect((await marks())[0]).toEqual([true, false]);
    });

    it("notifies when it is more serious than the first time", async () => {
      await told(1, tg);
      await prisma.socialEvent.updateMany({ data: { severity: "info" } });
      expect((await line()).notified).toBe(1);
    });

    it("danger to life: only shown while the first alert is unread, and a refused line gives the mark back", async () => {
      // Mutant: the mark stays used although nothing was shown.
      await told(1, { ...tg, text: DANGER });
      await prisma.alert.updateMany({ data: { acknowledged: true } });
      expect((await line({ text: DANGER })).notified).toBe(1);
      expect((await marks())[0]).toEqual([true, false]);
      await prisma.alert.deleteMany();
      await prisma.socialEvent.deleteMany();
      store.clear();
      await told(1, { ...tg, text: DANGER });
      expect((await line({ text: DANGER })).notified).toBe(0);
    });

    it("two lines at once: exactly one uses it", async () => {
      // Mutant: reading the mark and writing it are two steps.
      await told(1, tg);
      const [event] = await prisma.socialEvent.findMany({ where: { childId } });
      const { familyId } = await prisma.child.findUniqueOrThrow({ where: { id: childId } });
      const ask = (id: string) => showLateRead({
        childId, familyId, sourceEventId: id, appName: "telegram", contact: "Lina", templateHash: event!.templateHash,
        usesNoticeOf: { deviceId: device.id, writtenAt: null }, severity: "warning", concernTypes: [],
      });
      expect((await Promise.all(["a", "b", "c", "d"].map(ask))).filter(Boolean)).toHaveLength(1);
    });

    it("two messages told, two lines in the chat: both are only shown", async () => {
      await told(3, tg);
      await told(1, tg);
      expect((await line()).notified).toBe(0);
      expect((await line()).notified).toBe(0);
      expect((await line()).notified).toBe(1);
    });

    it("the same upload again adds nothing and uses nothing more", async () => {
      await told(1, tg);
      const eventId = crypto.randomUUID();
      await line({ eventId });
      expect((await line({ eventId })).notified).toBe(0);
      expect(meta((await alerts())[0]!).flaggedCount).toBe(2);
    });

    it("WhatsApp keeps its own rule: a line without the phone's mark notifies", async () => {
      // Mutant: §8 also applies where the phone knows that the line is new.
      await told(1);
      expect((await send()).notified).toBe(1);
    });
  });
});

describe("a message that may be older than its reading (ADR-0096)", () => {
  const MINUTE = 60_000;
  const line = { appName: "whatsapp", source: "screen", capturedAt: new Date(), writtenAt: null, capturedAgoMs: 0 };
  it.each<[string, Partial<Parameters<typeof mayBeOlder>[0]>, boolean]>([
    ["the line stood there for up to ten minutes", { maybeReadWithinMs: 10 * MINUTE }, false],
    ["for longer", { maybeReadWithinMs: 10 * MINUTE + 1 }, true],
    // Mutant: the wait on the phone counts as age.
    ["it was new when it was read, and waited three hours for the network", { maybeReadWithinMs: 181 * MINUTE, capturedAgoMs: 180 * MINUTE }, false],
    ["it was old when it was read, and waited too", { maybeReadWithinMs: 200 * MINUTE, capturedAgoMs: 180 * MINUTE }, true],
    ["WhatsApp can't tell", {}, true],
    ["another app can't tell", { appName: "telegram" }, true],
    ["another app's number is ignored", { appName: "telegram", maybeReadWithinMs: 0 }, true],
    ["the message has its own time", { writtenAt: new Date() }, false],
    ["the phone sent no time of reading", { capturedAt: null }, false],
    ["a notification", { source: "notification" }, false],
    ["a text message", { source: "sms" }, false],
  ])("%s", (_label, over, older) => {
    expect(mayBeOlder({ ...line, ...over })).toBe(older);
  });
});
