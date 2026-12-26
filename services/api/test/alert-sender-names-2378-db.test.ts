import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * ADR-0097 (#2378) on a real Postgres: after 90 days the sender's name leaves a message alert, with the message text,
 * and the alert stays. New alerts are written by the server's own code, so a new place for the name shows up here. Runs
 * on the loopback, trust-only osra_test_* database CI provides, in its own schema. Synthetic rows only. The session's
 * time zone is not UTC on purpose: the cutoff must not move with it.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "alert_names_2378";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The sender name tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "alert_names_2378");
  url.searchParams.set("options", "-c TimeZone=Asia/Dubai");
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
    // Publishing a new window: nothing was waiting.
    eval: async (_script: string, _keys: number, key: string, _queue: string, payload: string) => {
      store.set(key, payload);
      return [];
    },
    lrange: async () => [],
  }),
  publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
  setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { recordFlaggedSocialAlert } = await import("../src/lib/socialAlertWindow.js");
const { raiseAlertOnce } = await import("../src/lib/alerts.js");
const { HELPLINE_NO_NAME_BODY, resolveHelplineAlert } = await import("../src/lib/helplines.js");
const { childRemovedBody } = await import("../src/lib/childRemovedAlert.js");
const { applyVoteMute } = await import("../src/lib/senderMute.js");
const { applyRetention, RetentionError, RETENTION_PAGE_SIZE } = await import("../src/lib/usageModel.js");

type Tx = import("@prisma/client").Prisma.TransactionClient;
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = new Date("2026-12-26T02:00:00.000Z");
const DAY_MS = 86_400_000;
const daysAgo = (days: number) => new Date(NOW.getTime() - days * DAY_MS);
const run = (env = {}) => applyRetention(NOW, env as NodeJS.ProcessEnv);

describeDatabase("the sender's name leaves an alert after 90 days (ADR-0097)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await promisify(execFile)(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });
  beforeEach(async () => {
    store.clear();
    await prisma.alert.deleteMany();
    await prisma.socialSenderMute.deleteMany();
    await prisma.child.deleteMany();
    await prisma.family.deleteMany();
    await prisma.family.create({ data: { id: "fam", name: "Test", region: "EU" } });
    await prisma.child.create({ data: { id: "kid", familyId: "fam", displayName: "Kid", birthYear: 2015 } });
  });

  const rowOf = (id: string) => prisma.alert.findUniqueOrThrow({ where: { id } });

  /** One alert as the server writes it, for so many messages of one sender, with its last message so many days ago. */
  async function written(contact: string, days: number, over: { app?: string; secondCopy?: boolean; source?: string; messages?: number } = {}) {
    let id = "";
    for (let i = 0; i < (over.messages ?? 1); i += 1) {
      const result = await recordFlaggedSocialAlert({
        childId: "kid", familyId: "fam", childName: "Kid", sourceEventId: `event-${i}`,
        appName: over.app ?? "WhatsApp", contact, category: "social_concern", severity: "warning",
        concernTypes: ["cyberbullying"], secondCopy: over.secondCopy, source: over.source, now: daysAgo(days),
      });
      id = result.alertId!;
    }
    await prisma.alert.update({ where: { id }, data: { createdAt: daysAgo(days), lastActivityAt: daysAgo(days) } });
    return id;
  }

  // Mutants: leave out one of the three keys; keep the body; delete the alert; touch the other columns.
  it.each([
    ["one person", "Mia Canary", {}, "A contact sent a flagged message on WhatsApp"],
    ["a number", "+971500000001", {}, "A contact sent a flagged message on WhatsApp"],
    ["a group chat", "Class 7b Canary: Mia", {}, "A contact sent a flagged message on WhatsApp"],
    ["a name that repeats the sentence", "x sent a flagged message on y", {}, "A contact sent a flagged message on WhatsApp"],
    ["a second copy of the app", "Mia Canary", { secondCopy: true }, "A contact sent a flagged message on WhatsApp (second copy)"],
    ["several messages", "Mia Canary", { messages: 3 }, "3 concerning messages on WhatsApp"],
    ["a video", "Canary Channel", { app: "youtube", source: "video" }, "Concerning content on YouTube"],
  ])("%s: the name goes, the rest stays", async (_case, contact, over, body) => {
    const id = await written(contact, 91, over);
    const before = await rowOf(id);
    expect(JSON.stringify(before)).toContain(contact);

    expect((await run()).alertSenderNames).toBe(1);

    const after = await rowOf(id);
    const { contact: _name, contactKey, bodyParams, ...rest } = before.metadata as Record<string, unknown>;
    const { contact: _again, ...params } = bodyParams as Record<string, unknown>;
    expect(contactKey).toMatch(/^[0-9a-f]{32}$/);
    expect(after).toEqual({ ...before, body, metadata: { ...rest, bodyParams: params } });
    expect(JSON.stringify(after)).not.toContain(contact);
    expect(JSON.stringify(after)).not.toContain(contactKey);

    // A second run finds nothing and changes nothing.
    expect((await run()).alertSenderNames).toBe(0);
    expect(await rowOf(id)).toEqual(after);
  });

  // Mutants: count from `createdAt`; `<=`; compare with the session's time zone; follow a raised RETENTION_DAYS.
  it("counts 90 days from the last message, to the millisecond, also when RETENTION_DAYS is raised", async () => {
    const rows = {
      day89: { createdAt: daysAgo(89), lastActivityAt: daysAgo(89) },
      day91: { createdAt: daysAgo(91), lastActivityAt: daysAgo(91) },
      exactly90: { createdAt: daysAgo(90), lastActivityAt: daysAgo(90) },
      just: { createdAt: daysAgo(90), lastActivityAt: new Date(daysAgo(90).getTime() - 1) },
      wroteAgain: { createdAt: daysAgo(200), lastActivityAt: daysAgo(7) },
    };
    await prisma.alert.createMany({ data: Object.entries(rows).map(([id, times]) => old(id, times)) });
    expect((await run({ RETENTION_DAYS: "365" })).alertSenderNames).toBe(2);
    const named = (await prisma.alert.findMany({ orderBy: { id: "asc" } }))
      .filter((row) => JSON.stringify(row).includes("Canary")).map((row) => row.id);
    expect(named).toEqual(["day89", "exactly90", "wroteAgain"]);
    // A shorter period of the message text takes the name along.
    expect((await run({ RETENTION_DAYS: "30" })).alertSenderNames).toBe(2);
  });

  /** An alert as the first versions of the server wrote it: no digest, no body key. */
  const old = (id: string, over: object = {}) => ({
    id, childId: "kid", familyId: "fam", severity: "warning", category: "social_concern",
    title: "Social concern in WhatsApp", body: "Mia Canary sent a flagged message on WhatsApp",
    createdAt: daysAgo(91), lastActivityAt: daysAgo(91),
    metadata: { app: "WhatsApp", contact: "Mia Canary", concernTypes: ["grooming"] }, ...over,
  });

  // Mutants: one of the three categories missing; ask for `contactKey` only; no check that metadata is an object.
  it("cleans old alerts and the phone's own alert about a number, and leaves every other alert alone", async () => {
    const number = "971500000001";
    const others = {
      place: { category: "geofence", body: "Arrived", metadata: { label: "contact" } },
      aiWithoutVideo: { category: "ai_concern", title: "Kept", body: "Kept", metadata: { concernTypes: ["violence"] } },
      sos: { category: "sos", body: "SOS", metadata: { contact: "kept" } },
      list: { metadata: ["contact"] },
      text: { metadata: "contact" },
    };
    await prisma.alert.createMany({
      data: [
        old("first"),
        old("game", { category: "gaming_chat" }),
        old("onlyParams", { metadata: { app: "WhatsApp", bodyParams: { app: "WhatsApp", contact: "Mia Canary" } } }),
        old("number", {
          category: "unknown_contact", title: "Unknown contact", body: `Child contacted/received from ${number} via sms`,
          metadata: { contact: number, bodyKey: "alertBodyUnknownContact", bodyParams: {} },
        }),
        ...Object.entries(others).map(([id, over]) => old(id, over)),
      ],
    });
    const before = await prisma.alert.findMany({ where: { id: { in: Object.keys(others) } }, orderBy: { id: "asc" } });
    expect((await run()).alertSenderNames).toBe(4);
    expect(await prisma.alert.findMany({ where: { id: { in: Object.keys(others) } }, orderBy: { id: "asc" } })).toEqual(before);
    for (const id of ["first", "game"]) {
      expect(await rowOf(id)).toMatchObject({
        body: "A contact sent a flagged message on WhatsApp", metadata: { app: "WhatsApp", concernTypes: ["grooming"] },
      });
    }
    expect((await rowOf("onlyParams")).metadata).toEqual({ app: "WhatsApp", bodyParams: { app: "WhatsApp" } });
    const row = await rowOf("number");
    expect(row.body).toBe("Your child was contacted by an unknown person.");
    expect(row.metadata).toEqual({ bodyKey: "alertBodyUnknownContact", bodyParams: {} });
    expect(JSON.stringify(await prisma.alert.findMany({ where: { id: { in: ["first", "game", "onlyParams", "number"] } } })))
      .not.toMatch(/Canary|971500000001/);
  });

  // Mutants: keep the title; keep the body; leave out one of the three places; change the title of other alerts.
  it("a flagged video loses its channel, title and id, also in the first version of that alert", async () => {
    const video = {
      category: "ai_concern", title: "YouTube video flagged: Canary holiday", severity: "critical",
      body: "A video with sensitive content was opened on YouTube (Mia Canary)",
      metadata: {
        videoId: "canaryId001", channel: "Mia Canary", concernTypes: ["violence"],
        bodyKey: "alertBodyYouTubeFlagged", bodyParams: { channel: "Mia Canary" },
      },
    };
    const { bodyKey: _key, bodyParams: _params, ...firstVersion } = video.metadata;
    await prisma.alert.createMany({
      data: [
        old("video", video), old("firstVideo", { ...video, metadata: firstVersion }),
        old("paramsOnly", { ...video, metadata: { bodyParams: { channel: "Mia Canary" } } }),
        old("noChannel", { ...video, metadata: { videoId: "canaryId001", channel: "", concernTypes: ["violence"] } }),
        old("newVideo", { ...video, lastActivityAt: daysAgo(89) }),
      ],
    });
    const before = await rowOf("video");
    expect((await run()).alertSenderNames).toBe(4);
    expect(await rowOf("video")).toEqual({
      ...before, title: "Concerning content", body: "A flagged YouTube video was watched.",
      metadata: { concernTypes: ["violence"], bodyKey: "alertBodyYouTubeFlagged", bodyParams: {} },
    });
    expect(await rowOf("newVideo")).toMatchObject(video);
    const cleaned = await prisma.alert.findMany({ where: { id: { not: "newVideo" } } });
    expect(JSON.stringify(cleaned)).not.toMatch(/canary/i);
    expect((await run()).alertSenderNames).toBe(0);
  });

  // Mutants: stop after the first page; let the first failure end the loop, or swallow it.
  it("works through more than one page and passes over a row that fails", async () => {
    await prisma.alert.createMany({ data: Array.from({ length: RETENTION_PAGE_SIZE + 3 }, (_, i) => old(`p${i}`)) });
    await prisma.$executeRawUnsafe(`CREATE FUNCTION "${SCHEMA}".refuse_p1() RETURNS trigger LANGUAGE plpgsql AS
      $$ BEGIN IF NEW.id = 'p1' THEN RAISE EXCEPTION 'canary %', OLD.body; END IF; RETURN NEW; END $$`);
    await prisma.$executeRawUnsafe(`CREATE TRIGGER refuse_p1 BEFORE UPDATE ON "${SCHEMA}"."Alert"
      FOR EACH ROW EXECUTE FUNCTION "${SCHEMA}".refuse_p1()`);
    try {
      const error = await run().catch((err: unknown) => err);
      expect(error).toBeInstanceOf(RetentionError);
      expect((error as InstanceType<typeof RetentionError>).failed).toEqual(["alert_sender_names"]);
      expect(`${JSON.stringify(error)} ${String(error)}`).not.toMatch(/canary/i);
    } finally {
      await prisma.$executeRawUnsafe(`DROP FUNCTION "${SCHEMA}".refuse_p1() CASCADE`);
    }
    expect(await prisma.alert.count({ where: { body: { contains: "Canary" } } })).toBe(1);
    expect((await run()).alertSenderNames).toBe(1);
  });

  /** Runs the job while another transaction holds the alert, and ends that transaction once the job waits for it. */
  async function runAgainst<T = Awaited<ReturnType<typeof run>>>(
    change: (tx: Tx) => Promise<unknown>, waiting = 'UPDATE "Alert" SET body', start = run as () => Promise<T>,
  ) {
    let release!: () => void;
    const held = new Promise<void>((resolve) => { release = resolve; });
    let locked!: () => void;
    const ready = new Promise<void>((resolve) => { locked = resolve; });
    const other = prisma.$transaction(async (tx) => {
      await change(tx);
      locked();
      await held;
    }, { timeout: 20_000 });
    await ready;
    const job = start();
    await vi.waitFor(async () => {
      const [{ n }] = await prisma.$queryRaw<{ n: bigint }[]>`
        SELECT count(*) AS n FROM pg_stat_activity
        WHERE datname = current_database() AND wait_event_type = 'Lock' AND position(${waiting} in query) > 0`;
      expect(Number(n)).toBe(1);
    }, { timeout: 10_000 });
    release();
    await other;
    return job;
  }

  // Mutants: leave the date, or the check for a name, out of the UPDATE; write back the metadata read before.
  it("an alert changed at the same moment keeps the change, and one with a new message keeps its name", async () => {
    await prisma.alert.create({ data: old("a") });
    const again = await runAgainst((tx) => tx.alert.update({
      where: { id: "a" }, data: { lastActivityAt: NOW, attemptCount: 2, body: "2 concerning messages on WhatsApp" },
    }));
    expect(again.alertSenderNames).toBe(0);
    expect(await rowOf("a")).toMatchObject({ body: "2 concerning messages on WhatsApp", metadata: { contact: "Mia Canary" } });

    await prisma.alert.create({ data: old("b") });
    const read = await runAgainst((tx) => tx.alert.update({
      where: { id: "b" }, data: { acknowledged: true, metadata: { app: "WhatsApp", contact: "Mia Canary", reviewedFlaggedCount: 1 } },
    }));
    expect(read.alertSenderNames).toBe(1);
    expect(await rowOf("b")).toMatchObject({ acknowledged: true });
    expect((await rowOf("b")).metadata).toEqual({ app: "WhatsApp", reviewedFlaggedCount: 1 });

    await prisma.alert.create({ data: old("c") });
    const gone = await runAgainst((tx) => tx.alert.update({ where: { id: "c" }, data: { metadata: { app: "WhatsApp" } } }));
    expect(gone.alertSenderNames).toBe(0);
  });

  const mute = (id: string, expiresAt: Date | null) => ({
    id, familyId: "fam", childId: "kid", senderKey: id, kind: expiresAt ? "person" : "business", app: "WhatsApp",
    templateHash: expiresAt ? "words" : "", createdAt: daysAgo(400), expiresAt,
  });

  // Mutants: `lt`; delete the ones without an end; go by `createdAt`.
  it('deletes a "Not concerning" whose time is over, and only that', async () => {
    await prisma.socialSenderMute.createMany({
      data: [mute("over", daysAgo(1)), mute("now", NOW), mute("tomorrow", daysAgo(-1)), mute("business", null)],
    });
    expect((await run()).expiredSenderMutes).toBe(2);
    expect((await prisma.socialSenderMute.findMany({ orderBy: { id: "asc" } })).map((row) => row.id)).toEqual(["business", "tomorrow"]);
    expect((await run()).expiredSenderMutes).toBe(0);
  });

  it("a vote at the same moment is not lost, whichever comes first", async () => {
    const vote = (client?: Tx) => applyVoteMute({
      familyId: "fam", childId: "kid", senderKey: "m", kind: "person", app: "WhatsApp", templateHash: "words", now: NOW,
    }, client as never);
    const ends = async () => (await prisma.socialSenderMute.findMany()).map((row) => row.expiresAt);
    await prisma.socialSenderMute.create({ data: mute("m", daysAgo(1)) });
    const voteFirst = await runAgainst(vote, "DELETE FROM");
    expect(voteFirst.expiredSenderMutes).toBe(0);
    expect(await ends()).toEqual([daysAgo(-7)]);

    await prisma.socialSenderMute.updateMany({ data: { expiresAt: daysAgo(1) } });
    await runAgainst(
      (tx) => tx.socialSenderMute.deleteMany({ where: { expiresAt: { lte: NOW } } }), 'INTO', () => vote(),
    );
    expect(await ends()).toEqual([daysAgo(-7)]);
  });

  const search = (id: string, metadata: object, days = 91) => ({
    id, familyId: "fam", childId: "kid", severity: "warning", category: "ai_concern", title: "Search query concern on google",
    body: "A concerning search was conducted on google", createdAt: daysAgo(200), lastActivityAt: daysAgo(days), metadata,
  });
  const url = "https://search.example/?q=canary";

  // Mutants: every alert with a `url`; only one of the two forms; `createdAt`; `<=`; without the time zone; keep the row.
  it("the address leaves an older search alert after 90 days, and nothing else changes", async () => {
    await prisma.alert.createMany({
      data: [
        search("byEngine", { url, engine: "google", concernTypes: ["violence"] }),
        search("byKey", { url, bodyKey: "alertBodySearchFlagged", bodyParams: { engine: "google" } }),
        search("today", { url, engine: "google" }, 90), search("recent", { url, engine: "google" }, 89),
        search("noSearch", { url }), search("noText", { url, engine: 1 }), search("clean", { engine: "google" }),
      ],
    });
    const rows = () => prisma.alert.findMany({ orderBy: { id: "asc" } });
    const before = await rows();
    expect((await run()).alertSearchUrls).toBe(2);
    expect(await rows()).toEqual(before.map((row) => {
      if (!["byEngine", "byKey"].includes(row.id)) return row;
      const { url: _url, ...metadata } = row.metadata as Record<string, unknown>;
      return { ...row, metadata };
    }));
    expect((await run()).alertSearchUrls).toBe(0);
    expect((await run({ RETENTION_DAYS: "30" })).alertSearchUrls).toBe(2);
  });

  // Mutants: leave the date, the kind of alert or the field out of the UPDATE; write back the metadata read before.
  it("a search alert that changes at the same moment is judged by what it is then", async () => {
    const metadata = { url, engine: "google" };
    const changed = async (data: object) => {
      await prisma.alert.deleteMany();
      await prisma.alert.create({ data: search("s", metadata) });
      const result = await runAgainst(
        (tx) => tx.alert.update({ where: { id: "s" }, data }), "SET metadata = metadata - 'url'",
      );
      return { cleaned: result.alertSearchUrls, metadata: (await rowOf("s")).metadata };
    };
    expect(await changed({ lastActivityAt: NOW })).toEqual({ cleaned: 0, metadata });
    expect(await changed({ metadata: { url, engine: 1 } })).toEqual({ cleaned: 0, metadata: { url, engine: 1 } });
    expect(await changed({ metadata: { engine: "google" } })).toEqual({ cleaned: 0, metadata: { engine: "google" } });
    expect(await changed({ metadata: { ...metadata, reviewed: true } }))
      .toEqual({ cleaned: 1, metadata: { engine: "google", reviewed: true } });
  });

  // Mutants: leave the date, the kind of alert or the field out of a SELECT. The UPDATE would still protect the rows.
  it("the nightly run reads no search alert, window title or removed child that needs no work", async () => {
    await prisma.alert.createMany({
      data: [search("recent", { url, engine: "google" }, 89), search("noSearch", { url }), search("clean", { engine: "google" }),
        { ...search("removed", { bodyKey: "alertBodyChildDeletedNoName", bodyParams: { who: "Nadia" } }), category: "child_deleted" }],
    });
    const read = vi.spyOn(prisma, "$queryRaw");
    try {
      await run();
      const pages = await Promise.all(read.mock.results.map(({ value }) => value));
      expect(pages.length).toBeGreaterThanOrEqual(4);
      expect(pages.flat()).toEqual([]);
    } finally {
      read.mockRestore();
    }
  });

  // Mutants: wait 90 days; only one kind of alert; stop after the first page; drop another field.
  it("a stored window title leaves every alert at any age, and nothing else changes", async () => {
    const row = (id: string, category: string, days: number, metadata: object) => ({ ...search(id, metadata, days), category });
    await prisma.alert.createMany({
      data: [
        row("new", "app_blocked", 0, { process: "game", windowTitle: "canary page" }),
        row("old", "screen_time_exceeded", 300, { process: "game", windowTitle: "" }),
        row("without", "app_blocked", 300, { process: "game" }),
        ...Array.from({ length: RETENTION_PAGE_SIZE }, (_, i) => row(`p${i}`, "app_blocked", 10, { windowTitle: "canary page" })),
      ],
    });
    const before = await prisma.alert.findMany({ orderBy: { id: "asc" } });
    expect((await run()).alertWindowTitles).toBe(RETENTION_PAGE_SIZE + 2);
    expect(await prisma.alert.findMany({ orderBy: { id: "asc" } })).toEqual(before.map((alert) => {
      const { windowTitle: _title, ...metadata } = alert.metadata as Record<string, unknown>;
      return { ...alert, metadata };
    }));
    expect((await run()).alertWindowTitles).toBe(0);
  });

  /** Written by the server's own code, so a new place for the service's name shows up here. */
  async function helpline(id: string, serviceId: string, days: number, held = false) {
    const { params, dedupeKey, ...rest } = resolveHelplineAlert({ serviceId }, daysAgo(days));
    const { alert } = await raiseAlertOnce({
      ...rest, params, dedupeKey: `${held ? "held|" : ""}${dedupeKey}`, childId: "kid", familyId: "fam", severity: "warning",
      category: "helpline_visit", skipPush: true,
    });
    await prisma.alert.update({ where: { id: alert.id }, data: { id, createdAt: daysAgo(days), lastActivityAt: daysAgo(days) } });
  }
  const clean = {
    title: "Connection to a help or crisis service", body: HELPLINE_NO_NAME_BODY, dedupeKey: null,
    metadata: { bodyKey: "alertBodyHelplineVisitNoName", bodyParams: {} },
  };

  // Mutants: leave out one key, the text or `dedupeKey`; keep the old `bodyKey`; `createdAt`; `<=`; every kind of alert.
  it("an alert about a help service no longer says which one after 90 days", async () => {
    await helpline("old", "kidshelpphone", 91);
    await helpline("held", "kidshelpphone", 92, true);
    await helpline("today", "kidshelpphone", 90);
    await helpline("recent", "kidshelpphone", 89);
    await helpline("unknown", "no-such-service", 95);
    await prisma.alert.createMany({
      data: [
        { id: "firstVersion", familyId: "fam", childId: "kid", severity: "warning", category: "helpline_visit",
          title: clean.title, body: "Your child visited Kids Help Phone.", createdAt: daysAgo(100), lastActivityAt: daysAgo(100) },
        { id: "other", familyId: "fam", childId: "kid", severity: "warning", category: "app_blocked", title: "Kept", body: "Kept",
          dedupeKey: "kept", metadata: { serviceId: "kept", bodyParams: { service: "kept" } }, lastActivityAt: daysAgo(100) },
      ],
    });
    const names = ["old", "held", "firstVersion"];
    const kept = () => prisma.alert.findMany({ where: { id: { notIn: names } }, orderBy: { id: "asc" } });
    const [before, keptBefore] = [await rowOf("old"), await kept()];
    expect(JSON.stringify(before)).toMatch(/Kids Help Phone/);
    expect((await run()).alertHelplineNames).toBe(3);
    expect(await rowOf("old")).toEqual({ ...before, ...clean });
    for (const id of names) expect(await rowOf(id)).toMatchObject(clean);
    expect(JSON.stringify(await prisma.alert.findMany({ where: { id: { in: names } } }))).not.toMatch(/kids.?help/i);
    expect(await kept()).toEqual(keptBefore);
    expect((await run()).alertHelplineNames).toBe(0);
  });

  // Mutants: leave the date out of the UPDATE.
  it("a help service alert that is counted again at the same moment keeps the name", async () => {
    await helpline("h", "kidshelpphone", 91);
    const before = await rowOf("h");
    const result = await runAgainst(
      (tx) => tx.alert.update({ where: { id: "h" }, data: { lastActivityAt: NOW } }), '"dedupeKey" = NULL',
    );
    expect(result.alertHelplineNames).toBe(0);
    expect(await rowOf("h")).toEqual({ ...before, lastActivityAt: NOW });
  });

  // Mutants: a date condition; leave the title, the text or the params; every kind of alert; read a clean row again.
  it("an alert about a removed child loses the child's name at any age", async () => {
    const old = (id: string, days: number, metadata: object) => ({
      id, familyId: "fam", childId: null, severity: "warning", category: "child_deleted", title: "Mia Canary was removed",
      body: "Nadia removed Mia Canary from your family on OSRA.", metadata, createdAt: daysAgo(days), lastActivityAt: daysAgo(days),
    });
    const named = { bodyKey: "alertBodyChildDeleted", bodyParams: { who: "Nadia", child: "Mia Canary" } };
    await prisma.alert.createMany({
      data: [old("new", 0, named), old("old", 200, named), old("noDetails", 3, {}),
        { ...old("other", 1, named), category: "protection_ended" }],
    });
    const [before, other] = [await rowOf("new"), await rowOf("other")];
    expect((await run()).alertRemovedChildNames).toBe(3);
    const clean = {
      title: "Child removed", body: childRemovedBody("Nadia"),
      metadata: { bodyKey: "alertBodyChildDeletedNoName", bodyParams: { who: "Nadia" } },
    };
    expect(await rowOf("new")).toEqual({ ...before, ...clean });
    expect(await rowOf("old")).toMatchObject(clean);
    const { title, body, metadata } = await rowOf("noDetails");
    expect({ title, body, metadata }).toEqual({
      ...clean, body: childRemovedBody("A parent"), metadata: { ...clean.metadata, bodyParams: {} },
    });
    expect(await rowOf("other")).toEqual(other);
    expect((await run()).alertRemovedChildNames).toBe(0);
  });

  // Mutants: keep SocialEvent, or a text message in the activity log, on the raw period; take all activity along.
  it("the message goes after 90 days too when RETENTION_DAYS is raised, and other activity keeps its period", async () => {
    const event = (id: string, days: number) => ({ id, childId: "kid", app: "WhatsApp", contact: "Mia Canary", createdAt: daysAgo(days) });
    await prisma.socialEvent.createMany({ data: [event("e89", 89), event("e91", 91)] });
    const activity = (type: string, days: number) => ({ id: `${type}${days}`, childId: "kid", type, ts: daysAgo(days), payload: {} });
    await prisma.activityEvent.createMany({
      data: ["sms", "call", "app_usage"].flatMap((type) => [activity(type, 89), activity(type, 91)]),
    });
    await run({ RETENTION_DAYS: "365" });
    expect((await prisma.socialEvent.findMany()).map((row) => row.id)).toEqual(["e89"]);
    expect((await prisma.activityEvent.findMany()).map((row) => row.id).sort())
      .toEqual(["app_usage89", "app_usage91", "call89", "sms89"]);
  });
});
