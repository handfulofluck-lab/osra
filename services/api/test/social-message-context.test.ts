import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { decryptForFamily, encryptForFamily } from "@familyshield/crypto";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

const { publishFamilyEventMock, redisHolder } = vi.hoisted(() => ({
  publishFamilyEventMock: vi.fn(async () => undefined),
  redisHolder: { current: null as unknown },
}));

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("../src/redis.js", () => ({ getRedis: () => redisHolder.current }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: publishFamilyEventMock }));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => ({ sent: 0, failed: 0 })) }));

const { signV2 } = await import("../src/lib/internalAuth.js");
const { socialRoutes } = await import("../src/routes/social.js");
const {
  CONTEXT_LINE_MAX_CHARS,
  CONTEXT_POST_GRACE_MS,
  CONTEXT_POST_WINDOW_MS,
  decryptSocialContext,
  encryptSocialContext,
  issueContextReceipt,
  isWithinPostContextWindow,
  mergeSocialContext,
  verifyContextReceipt,
} = await import("../src/lib/socialMessageContext.js");

const DEVICE_SECRET = "dev-secret-item7-abcdef0123456789";
const OTHER_DEVICE_SECRET = "other-device-secret-9876543210abcd";
const VAULT_KEY = Buffer.alloc(32, 9).toString("base64");
const CHILD = { id: "child-1", familyId: "fam-1", displayName: "Tariq", birthYear: 2014, family: { timezone: "Asia/Dubai" } };
const DEVICE = { id: "dev-1", childId: "child-1", internalSecret: DEVICE_SECRET, revokedAt: null };
const OTHER_DEVICE = { id: "dev-2", childId: "child-2", internalSecret: OTHER_DEVICE_SECRET, revokedAt: null };
const FLAGGED_TEXT = "you loser, nobody likes you";

function signBody(body: Record<string, unknown>, deviceId = DEVICE.id, secret = DEVICE_SECRET) {
  const payload = JSON.stringify(body);
  return {
    payload,
    headers: {
      "content-type": "application/json",
      "x-device-id": deviceId,
      ...signV2(secret, payload),
    },
  };
}

describe("#1305 item 7 — opaque receipt & 3-before / 3-after message context (ADR-0053)", () => {
  const prevEnv = { ...process.env };

  beforeEach(() => {
    resetPrismaMock();
    redisHolder.current = new MockRedis();
    publishFamilyEventMock.mockClear();
    process.env.VAULT_KEY = VAULT_KEY;
    process.env.SOCIAL_MESSAGE_CONTEXT_ENABLED = "true";
    delete process.env.AI_ENGINE_URL;
    delete process.env.OSRA_DEPLOYMENT_SCOPE;
    delete process.env.OSRA_STAGING_AI_ALL_CHILDREN;
    delete process.env.OSRA_STAGING_QA_ANALYZER_ENABLED;

    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id?: string } }) => {
      if (where?.id === DEVICE.id) return DEVICE;
      if (where?.id === OTHER_DEVICE.id) return OTHER_DEVICE;
      return null;
    });
    prismaMock.device.findMany.mockResolvedValue([DEVICE]);
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", status: "granted", revokedAt: null });
    prismaMock.aiScanUsage.upsert.mockResolvedValue({});
    prismaMock.socialEvent.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "se-flagged-1",
      createdAt: new Date(),
      ...data,
    }));
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-1",
      createdAt: new Date(),
      ...data,
    }));
    prismaMock.alert.findMany.mockResolvedValue([]);
    prismaMock.alert.update.mockImplementation(async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => ({
      id: where.id,
      childId: CHILD.id,
      category: "social_concern",
      severity: "warning",
      title: "Social concern",
      body: "Flagged in WhatsApp",
      createdAt: new Date(),
      ...data,
    }));
  });

  afterEach(() => {
    for (const key of Object.keys(process.env)) {
      if (!(key in prevEnv)) delete process.env[key];
    }
    Object.assign(process.env, prevEnv);
    vi.restoreAllMocks();
  });

  // Mutant: issuing contextReceipt or accepting POST /v1/social/context when SOCIAL_MESSAGE_CONTEXT_ENABLED
  // is unset/false fails this test.
  it("never issues a contextReceipt and refuses POST /v1/social/context when switch is OFF", async () => {
    delete process.env.SOCIAL_MESSAGE_CONTEXT_ENABLED;
    const app = await buildApp(socialRoutes, "/v1/social");

    const signedScan = signBody({
      childId: CHILD.id,
      deviceId: DEVICE.id,
      app: "whatsapp",
      contact: "Peer",
      text: FLAGGED_TEXT,
    });
    const scanRes = await app.inject({ method: "POST", url: "/v1/social/scan", headers: signedScan.headers, payload: signedScan.payload });
    expect(scanRes.statusCode).toBe(200);
    // Exact legacy response shape preserved when switch is OFF.
    expect(scanRes.json()).toEqual({ flagged: true, severity: "warning", concernTypes: ["cyberbullying"] });
    expect(scanRes.json()).not.toHaveProperty("contextReceipt");

    const receipt = issueContextReceipt({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id });
    const signedCtx = signBody({
      deviceId: DEVICE.id,
      receipt,
      before: [{ text: "prior line", direction: "inbound" }],
    });
    const ctxRes = await app.inject({ method: "POST", url: "/v1/social/context", headers: signedCtx.headers, payload: signedCtx.payload });
    expect(ctxRes.statusCode).toBe(403);
    expect(ctxRes.json()).toEqual({ error: "message_context_disabled" });
    expect(prismaMock.socialEvent.update).not.toHaveBeenCalled();
    await app.close();
  });

  // Mutant: issuing contextReceipt on benign messages (flagged: false) fails this test.
  it("issues an opaque device-bound contextReceipt ONLY for concerning verdicts, never benign traffic", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");

    const benignSigned = signBody({
      deviceId: DEVICE.id,
      items: [
        { childId: CHILD.id, deviceId: DEVICE.id, app: "whatsapp", contact: "Peer", text: "see you at football practice" },
        { childId: CHILD.id, deviceId: DEVICE.id, app: "whatsapp", contact: "Peer", text: FLAGGED_TEXT },
      ],
    });
    const res = await app.inject({ method: "POST", url: "/v1/social/scan", headers: benignSigned.headers, payload: benignSigned.payload });
    expect(res.statusCode).toBe(200);
    const results = res.json().results as Array<Record<string, unknown>>;
    expect(results[0]).toEqual({ ok: true, flagged: false, severity: "info", concernTypes: [] });
    expect(results[0]).not.toHaveProperty("contextReceipt");

    expect(results[1]).toMatchObject({ ok: true, flagged: true, severity: "warning", concernTypes: ["cyberbullying"] });
    const receipt = results[1].contextReceipt as string;
    expect(typeof receipt).toBe("string");
    // Opaque receipt must not embed raw plaintext or conversation scope keys.
    expect(receipt).not.toContain(FLAGGED_TEXT);
    const verified = verifyContextReceipt(receipt);
    expect(verified).toEqual({
      ok: true,
      claims: expect.objectContaining({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id }),
    });
    await app.close();
  });

  // Mutant: duplicating overlapping before/after updates, exceeding 3+3 lines, leaking message text
  // into Alert.metadata, or failing to publish a realtime refresh breaks this test.
  it("uploads encrypted 3-before + incremental 3-after via receipt and updates existing Alert counts-only", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    let storedCipher: string | null = null;
    const createdAt = new Date(Date.now() - 20_000);
    prismaMock.$queryRaw.mockImplementation(async () => ([{
      id: "se-flagged-1",
      childId: CHILD.id,
      contextCipher: storedCipher,
      createdAt,
      familyId: CHILD.familyId,
    }]));
    prismaMock.socialEvent.update.mockImplementation(async ({ data }: { data: { contextCipher: string } }) => {
      storedCipher = data.contextCipher;
      return { id: "se-flagged-1", contextCipher: storedCipher };
    });
    prismaMock.alert.findMany.mockResolvedValue([
      {
        id: "alert-1",
        childId: CHILD.id,
        category: "social_concern",
        severity: "warning",
        title: "Social concern",
        body: "Flagged in WhatsApp",
        metadata: { app: "whatsapp", primarySocialEventId: "se-flagged-1", flaggedCount: 1 },
        createdAt,
      },
    ]);

    const receipt = issueContextReceipt({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id });

    // Initial post after concerning receipt: 3 before lines.
    const r1 = signBody({
      deviceId: DEVICE.id,
      receipt,
      before: [
        { text: "before 1", direction: "inbound" },
        { text: "before 2", direction: "outbound" },
        { text: "before 3", direction: "inbound" },
      ],
    });
    const res1 = await app.inject({ method: "POST", url: "/v1/social/context", headers: r1.headers, payload: r1.payload });
    expect(res1.statusCode).toBe(200);
    expect(res1.json()).toEqual({ ok: true, alertUpdated: true, beforeCount: 3, afterCount: 0 });

    // First after line arrives.
    const r2 = signBody({
      deviceId: DEVICE.id,
      receipt,
      after: [{ text: "after 1", direction: "outbound" }],
    });
    const res2 = await app.inject({ method: "POST", url: "/v1/social/context", headers: r2.headers, payload: r2.payload });
    expect(res2.statusCode).toBe(200);
    expect(res2.json()).toEqual({ ok: true, alertUpdated: true, beforeCount: 3, afterCount: 1 });

    // Cumulative after lines 1..3 (must dedupe line 1 and close at 3).
    const r3 = signBody({
      deviceId: DEVICE.id,
      receipt,
      after: [
        { text: "after 1", direction: "outbound" },
        { text: "after 2", direction: "inbound" },
        { text: "after 3", direction: "outbound" },
      ],
    });
    const res3 = await app.inject({ method: "POST", url: "/v1/social/context", headers: r3.headers, payload: r3.payload });
    expect(res3.statusCode).toBe(200);
    expect(res3.json()).toEqual({ ok: true, alertUpdated: true, beforeCount: 3, afterCount: 3 });

    // Late 4th line must not exceed 3.
    const r4 = signBody({
      deviceId: DEVICE.id,
      receipt,
      after: [{ text: "after 4 ignored", direction: "inbound" }],
    });
    const res4 = await app.inject({ method: "POST", url: "/v1/social/context", headers: r4.headers, payload: r4.payload });
    expect(res4.statusCode).toBe(200);
    expect(res4.json().afterCount).toBe(3);

    // Ciphertext holds zero plaintext.
    expect(storedCipher).not.toBeNull();
    expect(storedCipher!).not.toContain("before 1");
    expect(storedCipher!).not.toContain("after 3");
    const decrypted = decryptSocialContext(storedCipher);
    expect(decrypted.before.map((l) => `${l.direction}:${l.text}`)).toEqual([
      "inbound:before 1",
      "outbound:before 2",
      "inbound:before 3",
    ]);
    expect(decrypted.after.map((l) => `${l.direction}:${l.text}`)).toEqual([
      "outbound:after 1",
      "inbound:after 2",
      "outbound:after 3",
    ]);

    // Alert metadata holds counts-only fields and ZERO message text.
    const lastMeta = prismaMock.alert.update.mock.calls.at(-1)![0].data.metadata as Record<string, unknown>;
    expect(lastMeta.contextBeforeCount).toBe(3);
    expect(lastMeta.contextAfterCount).toBe(3);
    expect(typeof lastMeta.contextUpdatedAt).toBe("string");
    const serialized = JSON.stringify(lastMeta);
    expect(serialized).not.toContain("before 1");
    expect(serialized).not.toContain("after 1");
    expect(serialized).not.toContain("after 3");

    // Silent realtime refresh published on the existing alert.
    expect(publishFamilyEventMock).toHaveBeenCalledTimes(4);
    expect(publishFamilyEventMock).toHaveBeenLastCalledWith(
      CHILD.familyId,
      expect.objectContaining({
        type: "alert",
        payload: expect.objectContaining({ id: "alert-1", childId: CHILD.id, category: "social_concern", updated: true }),
      }),
    );
    await app.close();
  });

  // Ahmed #1325 finding #3 regression.
  // Mutant: reading SocialEvent outside prisma.$transaction or dropping `FOR UPDATE OF se` lets two
  // concurrent uploads (before-sweep + first after-line) read the same null contextCipher and drop one write.
  it("serializes concurrent before-sweep and first after-line uploads via transactional FOR UPDATE lock", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    let storedCipher: string | null = null;
    const createdAt = new Date(Date.now() - 10_000);
    const seenSql: string[] = [];

    // Emulate Postgres row-level FOR UPDATE lock held until the transaction callback resolves.
    let lockChain = Promise.resolve();
    prismaMock.$transaction.mockImplementation(async (fn: (tx: typeof prismaMock) => Promise<unknown>) => {
      const waitPrev = lockChain;
      let release!: () => void;
      lockChain = lockChain.then(() => new Promise<void>((r) => { release = r; }));
      await waitPrev;
      try {
        return await fn(prismaMock);
      } finally {
        release();
      }
    });
    prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray) => {
      seenSql.push(strings.join("?"));
      // Artificial async yield inside the lock to expose any non-serialized read-modify-write.
      await new Promise((r) => setTimeout(r, 15));
      return [{
        id: "se-flagged-1",
        childId: CHILD.id,
        contextCipher: storedCipher,
        createdAt,
        familyId: CHILD.familyId,
      }];
    });
    prismaMock.socialEvent.update.mockImplementation(async ({ data }: { data: { contextCipher: string } }) => {
      await new Promise((r) => setTimeout(r, 15));
      storedCipher = data.contextCipher;
      return { id: "se-flagged-1", contextCipher: storedCipher };
    });

    const receipt = issueContextReceipt({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id });
    const reqBefore = signBody({
      deviceId: DEVICE.id,
      receipt,
      before: [
        { text: "before 1", direction: "inbound" },
        { text: "before 2", direction: "outbound" },
        { text: "before 3", direction: "inbound" },
      ],
    });
    const reqAfter = signBody({
      deviceId: DEVICE.id,
      receipt,
      after: [{ text: "after 1", direction: "outbound" }],
    });

    const [resBefore, resAfter] = await Promise.all([
      app.inject({ method: "POST", url: "/v1/social/context", headers: reqBefore.headers, payload: reqBefore.payload }),
      app.inject({ method: "POST", url: "/v1/social/context", headers: reqAfter.headers, payload: reqAfter.payload }),
    ]);

    expect(resBefore.statusCode).toBe(200);
    expect(resAfter.statusCode).toBe(200);
    expect(prismaMock.$transaction).toHaveBeenCalledTimes(2);
    expect(seenSql).toHaveLength(2);
    for (const sql of seenSql) {
      expect(sql).toMatch(/FOR UPDATE OF se/i);
    }
    const finalCtx = decryptSocialContext(storedCipher);
    expect(finalCtx.before.map((l) => l.text)).toEqual(["before 1", "before 2", "before 3"]);
    expect(finalCtx.after.map((l) => l.text)).toEqual(["after 1"]);
    await app.close();
  });

  // Mutant: skipping receipt signature check, device binding check, expiry check, or consent gate (428)
  // would accept forged, replayed-on-other-device, expired, or post-withdrawal context.
  it("rejects tampered, cross-device, expired receipts and revoked consent", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    const validReceipt = issueContextReceipt({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id });

    // 1. Missing HMAC -> 401
    const unauth = await app.inject({
      method: "POST",
      url: "/v1/social/context",
      payload: { deviceId: DEVICE.id, receipt: validReceipt, after: [{ text: "x", direction: "inbound" }] },
    });
    expect(unauth.statusCode).toBe(401);

    // 2. Tampered receipt -> 403 invalid_context_receipt
    const tampered = signBody({
      deviceId: DEVICE.id,
      receipt: `${validReceipt.slice(0, -1)}${validReceipt.endsWith("0") ? "1" : "0"}`,
      after: [{ text: "x", direction: "inbound" }],
    });
    const tamperedRes = await app.inject({ method: "POST", url: "/v1/social/context", headers: tampered.headers, payload: tampered.payload });
    expect(tamperedRes.statusCode).toBe(403);
    expect(tamperedRes.json()).toEqual({ error: "invalid_context_receipt" });

    // 3. Valid receipt for dev-1 replayed by dev-2 -> 403 context_receipt_device_mismatch
    const wrongDevice = signBody(
      { deviceId: OTHER_DEVICE.id, receipt: validReceipt, after: [{ text: "x", direction: "inbound" }] },
      OTHER_DEVICE.id,
      OTHER_DEVICE_SECRET,
    );
    const wrongDeviceRes = await app.inject({ method: "POST", url: "/v1/social/context", headers: wrongDevice.headers, payload: wrongDevice.payload });
    expect(wrongDeviceRes.statusCode).toBe(403);
    expect(wrongDeviceRes.json()).toEqual({ error: "context_receipt_device_mismatch" });

    // 4. Expired receipt -> 409 context_receipt_expired
    const expiredReceipt = issueContextReceipt({
      eventId: "se-flagged-1",
      childId: CHILD.id,
      deviceId: DEVICE.id,
      nowMs: Date.now() - CONTEXT_POST_WINDOW_MS - CONTEXT_POST_GRACE_MS - 5_000,
    });
    const expiredSigned = signBody({
      deviceId: DEVICE.id,
      receipt: expiredReceipt,
      after: [{ text: "late", direction: "inbound" }],
    });
    const expiredRes = await app.inject({ method: "POST", url: "/v1/social/context", headers: expiredSigned.headers, payload: expiredSigned.payload });
    expect(expiredRes.statusCode).toBe(409);
    expect(expiredRes.json()).toEqual({ error: "context_receipt_expired" });

    // 5. Consent withdrawn -> 428
    prismaMock.consentRecord.findFirst.mockResolvedValueOnce(null);
    const revokedSigned = signBody({
      deviceId: DEVICE.id,
      receipt: validReceipt,
      after: [{ text: "after withdrawal", direction: "inbound" }],
    });
    const revokedRes = await app.inject({ method: "POST", url: "/v1/social/context", headers: revokedSigned.headers, payload: revokedSigned.payload });
    expect(revokedRes.statusCode).toBe(428);
    expect(prismaMock.socialEvent.update).not.toHaveBeenCalled();
    await app.close();
  });

  // Mutant: forgetting to decrypt contextCipher in GET /v1/social/events would omit contextBefore/contextAfter.
  it("decrypts contextBefore and contextAfter in GET /v1/social/events and omits them when absent", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    const previewCipher = JSON.stringify(encryptForFamily(FLAGGED_TEXT, VAULT_KEY));
    const contextCipher = encryptSocialContext({
      before: [{ text: "before line", direction: "inbound" }],
      after: [{ text: "after line", direction: "outbound" }],
    });
    prismaMock.socialEvent.findMany.mockResolvedValue([
      {
        id: "se-with-ctx",
        app: "whatsapp",
        contact: "Peer",
        severity: "warning",
        previewCipher,
        contextCipher,
        concernTypes: ["cyberbullying"],
        createdAt: "2026-11-29T10:00:00.000Z",
        feedback: [],
      },
      {
        id: "se-no-ctx",
        app: "whatsapp",
        contact: "Peer",
        severity: "warning",
        previewCipher,
        contextCipher: null,
        concernTypes: ["cyberbullying"],
        createdAt: "2026-11-29T09:00:00.000Z",
        feedback: [],
      },
    ]);

    const res = await app.inject({
      method: "GET",
      url: `/v1/social/events?childId=${CHILD.id}`,
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const items = res.json().items;
    expect(items[0].contextBefore).toEqual([{ text: "before line", direction: "inbound" }]);
    expect(items[0].contextAfter).toEqual([{ text: "after line", direction: "outbound" }]);
    expect(items[1]).not.toHaveProperty("contextBefore");
    expect(items[1]).not.toHaveProperty("contextAfter");
    await app.close();
  });

  it("caps long context lines at 240 chars and validates window bounds purely", () => {
    const longText = "a".repeat(CONTEXT_LINE_MAX_CHARS + 60);
    const merged = mergeSocialContext(
      { before: [], after: [] },
      {
        before: [
          { text: "b1", direction: "inbound" },
          { text: "b2", direction: "outbound" },
          { text: "b3", direction: "inbound" },
          { text: longText, direction: "outbound" },
        ],
        after: [
          { text: "a1", direction: "inbound" },
          { text: "a2", direction: "outbound" },
          { text: "a3", direction: "inbound" },
          { text: "a4", direction: "outbound" },
        ],
      },
    );
    expect(merged.before).toHaveLength(3);
    expect(merged.before[0].text).toBe("b2");
    expect(merged.before[2].text).toHaveLength(CONTEXT_LINE_MAX_CHARS);
    expect(merged.after.map((l) => l.text)).toEqual(["a1", "a2", "a3"]);
    expect(isWithinPostContextWindow(new Date(1000), 1000 + CONTEXT_POST_WINDOW_MS)).toBe(true);
    expect(isWithinPostContextWindow(new Date(1000), 1000 + CONTEXT_POST_WINDOW_MS + CONTEXT_POST_GRACE_MS + 1)).toBe(false);
    const enc = encryptSocialContext(merged)!;
    const raw = JSON.parse(decryptForFamily(JSON.parse(enc), VAULT_KEY)) as { v: number };
    expect(raw.v).toBe(1);
  });
});
