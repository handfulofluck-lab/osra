import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp } from "./helpers.js";

/**
 * #1981, Ahmed's phone test of 25 Dec 2026: after a restart the phone reads an unread message again. It was stored a
 * second time and the parent got a notification although nothing new had arrived. On real PostgreSQL, because the
 * unique index is what decides when the same message arrives twice at once.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "message_replay_1981";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The message replay tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (target) target.searchParams.set("schema", SCHEMA);
const schemaUrl = target?.toString() ?? "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
/** Lets one case break the alert after the message is stored; every other case uses the real function. */
const alerting = vi.hoisted(() => ({ failNext: false }));
vi.mock("../src/lib/socialAlertWindow.js", async (original) => {
  const real = await original<typeof import("../src/lib/socialAlertWindow.js")>();
  return {
    ...real,
    recordFlaggedSocialAlert: async (input: Parameters<typeof real.recordFlaggedSocialAlert>[0]) => {
      if (alerting.failNext) {
        alerting.failNext = false;
        throw new Error("the server stopped here");
      }
      return real.recordFlaggedSocialAlert(input);
    },
  };
});

const { prisma } = await import("../src/db.js");
const { signV2 } = await import("../src/lib/internalAuth.js");
const { socialRoutes } = await import("../src/routes/social.js");
const { loadPreviewPermission, previewDisclosureId, previewToken, recordPreviewReport } = await import("../src/lib/incomingPreviews.js");
const { replayKey } = await import("../src/lib/messageReplay.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;

const PLAY = "child-android/1.2.0+2504 (play)";
const FLAGGED = "seriously you should kill yourself";
const AT = Date.UTC(2026, 11, 25, 9, 12, 0, 417);

describeDatabase("the same message read again after a restart (#1981)", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let childId: string;
  let device: { id: string; secret: string };

  const pair = async () => {
    const secret = `device-key-${crypto.randomUUID()}`;
    const row = await prisma.device.create({ data: { childId, platform: "android", model: "Synthetic", osVersion: "13", internalSecret: secret, clientFlavour: "play" } });
    // Set up as ADR-0090 asks: "Agree" was tapped on this phone, and it has notification access.
    const agreedDisclosureId = previewDisclosureId(await loadPreviewPermission(childId), row.id);
    await recordPreviewReport(childId, row.id, { agreedDisclosureId, notificationAccess: true });
    return { id: row.id, secret };
  };
  /** As the phone sends a preview: the chat is always uncertain, because a notification never proves who wrote. */
  const send = async (over: Record<string, unknown> = {}, from = device) => {
    const raw = JSON.stringify({
      childId, deviceId: from.id, app: "whatsapp", contact: "Test sender", contactUncertain: true, text: FLAGGED, source: "notification",
      previewToken: previewToken(await loadPreviewPermission(childId), from.id, String(over.app ?? "whatsapp")), messageAt: AT, messageIndex: 0, ...over,
    });
    return app.inject({
      method: "POST", url: "/v1/social/scan", payload: raw,
      headers: { "content-type": "application/json", "x-familyshield-device-id": from.id, "x-osra-client": PLAY, ...signV2(from.secret, raw) },
    });
  };
  const counts = async () => ({
    entries: await prisma.socialEvent.count({ where: { childId } }),
    alerts: await prisma.alert.count({ where: { childId } }),
  });

  beforeAll(async () => {
    vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "true");
    vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
    vi.stubEnv("INTERNAL_HMAC_SECRET", "test-internal-1981");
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
    await app?.close();
    vi.unstubAllEnvs();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  beforeEach(async () => {
    const family = await prisma.family.create({ data: { name: "Replay test", region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" } });
    const owner = await prisma.parent.create({
      data: { familyId: family.id, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
    });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic", birthYear: 2015 } });
    childId = child.id;
    await prisma.consentRecord.create({ data: { childId, parentId: owner.id, method: "sms_plus", jurisdiction: "OTHER" } });
    await prisma.ruleSet.create({ data: { childId, blockedCategories: [], allowedDomains: [], blockedDomains: [] } });
    device = await pair();
  });
  afterEach(() => { alerting.failNext = false; });

  it("stores and tells it once, also after a second restart", async () => {
    // Mutant: without the lookup every restart adds an entry and an alert, as on Ahmed's phone.
    const first = await send();
    expect(first.json()).toMatchObject({ flagged: true, severity: "critical" });
    for (let restart = 0; restart < 2; restart += 1) {
      const again = await send();
      expect(again.statusCode).toBe(200);
      expect(again.json()).toEqual({ flagged: true, severity: first.json().severity, concernTypes: first.json().concernTypes });
    }
    expect(await counts()).toEqual({ entries: 1, alerts: 1 });
  });

  it("knows it after 'Remove device' and a new pairing", async () => {
    // Mutant: the device id in the mark.
    await send();
    expect((await send({}, await pair())).statusCode).toBe(200);
    expect(await counts()).toEqual({ entries: 1, alerts: 1 });
  });

  it("keeps two real lines with the same words and the same time, and reads both again without a third", async () => {
    // Codex's case (NotificationCapturePolicyTest): 1, 2, 2. Mutant: a mark without the place in the window.
    await send({ messageIndex: 0 });
    expect((await counts()).entries).toBe(1);
    await send({ messageIndex: 0 });
    await send({ messageIndex: 1 });
    expect((await counts()).entries).toBe(2);
    await send({ messageIndex: 0 });
    await send({ messageIndex: 1 });
    expect(await counts()).toEqual({ entries: 2, alerts: 2 });
  });

  it.each([
    ["another time", { messageAt: AT + 1 }],
    ["another app", { app: "telegram" }],
    ["another sender", { contact: "Second sender" }],
    ["other words", { text: `${FLAGGED} now` }],
    ["the second copy of the app", { secondCopy: true }],
  ])("keeps %s as its own message", async (_label, over) => {
    // Mutant: leaving any one of them out of the mark loses a real message.
    await send();
    await send(over);
    expect(await counts()).toEqual({ entries: 2, alerts: 2 });
  });

  it.each([
    ["no time", { messageAt: undefined }],
    ["a time that is a word", { messageAt: "09:12" }],
    ["time zero", { messageAt: 0 }],
    ["a place that isn't a number", { messageIndex: "first" }],
  ])("in doubt (%s) checks and tells it as before", async (_label, over) => {
    // Mutant: refusing the item, or treating every message without a time as the same one.
    for (let i = 0; i < 2; i += 1) {
      const res = await send(over);
      expect(res.statusCode).toBe(200);
      expect(res.json()).toMatchObject({ flagged: true });
    }
    expect(await counts()).toEqual({ entries: 2, alerts: 2 });
    expect(await prisma.socialEvent.count({ where: { childId, replayKey: null } })).toBe(2);
  });

  it.each([
    ["an uncertain chat, as every preview is sent", { contactUncertain: true }],
    ["a confirmed chat", { contactUncertain: false }],
    ["no sender name", { contact: "" }],
    ["no sender name and nothing said about the chat", { contact: "", contactUncertain: undefined }],
  ])("knows a message from %s again", async (_label, over) => {
    // Ahmed's phone, 25 Dec: every preview was uncertain, so a mark for confirmed chats only would have changed nothing.
    await send(over);
    await send(over);
    await send(over);
    expect(await counts()).toEqual({ entries: 1, alerts: 1 });
    await send({ ...over, messageAt: AT + 1 });
    expect((await counts()).entries).toBe(2);
  });

  it("never lets an uncertain message stand for one from a confirmed chat", async () => {
    // The same message seen both ways stays two; joining them is #1721. Mutant: "uncertain" left out of the mark.
    await send({ contactUncertain: true });
    await send({ contactUncertain: false });
    expect(await counts()).toMatchObject({ entries: 2 });
  });

  it("treats a missing sender as uncertain, whatever the phone says", async () => {
    // Mutant: only the phone's word counts.
    await send({ contact: "", contactUncertain: false });
    await send({ contact: "  ", contactUncertain: true });
    expect(await counts()).toEqual({ entries: 1, alerts: 1 });
  });

  it("counts a missing place as the first", async () => {
    await send({ messageIndex: undefined });
    await send({ messageIndex: 0 });
    expect((await counts()).entries).toBe(1);
  });

  it("still raises the alert when the first try broke off after storing the message", async () => {
    // Mutant: treating every stored message as told loses this alert for good.
    alerting.failNext = true;
    expect((await send()).statusCode).toBe(500);
    expect(await counts()).toEqual({ entries: 1, alerts: 0 });
    expect((await send()).statusCode).toBe(200);
    expect(await counts()).toEqual({ entries: 1, alerts: 1 });
    await send();
    expect(await counts()).toEqual({ entries: 1, alerts: 1 });
  });

  it("keeps the first verdict for an alert that is still owed", async () => {
    // Mutant: asking again and taking today's answer; when the model is down the message would pass as harmless.
    const text = "see you at the park";
    const key = replayKey({ childId, app: "whatsapp", contact: "Test sender", contactUncertain: true, text, messageAt: AT, messageIndex: 0 });
    await prisma.socialEvent.create({ data: { childId, app: "whatsapp", contact: "Test sender", severity: "critical", concernTypes: ["grooming"], replayKey: key } });
    expect((await send({ text })).json()).toMatchObject({ flagged: true, severity: "critical", concernTypes: ["grooming"] });
    expect(await prisma.alert.findMany({ where: { childId }, select: { severity: true } })).toEqual([{ severity: "critical" }]);
  });

  it("stores it once when it arrives several times at the same moment", async () => {
    // Mutant: a plain insert without the unique index, or an unhandled conflict (500).
    const answers = await Promise.all(Array.from({ length: 6 }, () => send()));
    expect(answers.map((r) => r.statusCode)).toEqual(Array(6).fill(200));
    expect((await counts()).entries).toBe(1);
  });

  it("refuses a repeat like any message once previews are off", async () => {
    // Mutant: answering from the stored entry before the permission is checked.
    const lastToken = previewToken(await loadPreviewPermission(childId), device.id, "whatsapp");
    await send();
    vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "");
    try {
      expect((await send({ previewToken: lastToken })).statusCode).toBe(403);
    } finally {
      vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "true");
    }
  });

  it("leaves no mark for a harmless message", async () => {
    // S1: an unflagged message leaves nothing that could be guessed.
    expect((await send({ text: "see you at the park" })).json()).toMatchObject({ flagged: false });
    expect(await counts()).toEqual({ entries: 0, alerts: 0 });
  });
});
