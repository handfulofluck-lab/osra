import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { decryptForFamily, encryptForFamily } from "@familyshield/crypto";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

const { publishFamilyEventMock, publishJsonMock, redisHolder } = vi.hoisted(() => ({
  publishFamilyEventMock: vi.fn(async () => undefined),
  publishJsonMock: vi.fn(async () => undefined),
  redisHolder: { current: null as unknown },
}));

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("../src/redis.js", () => ({
  getRedis: () => redisHolder.current,
  publishJson: publishJsonMock,
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: publishFamilyEventMock }));
vi.mock("../src/lib/push/notify.js", () => ({
  notifyParentsOfAlert: vi.fn(async () => ({ sent: 0, failed: 0 })),
  wakeDeviceDetached: vi.fn(),
}));

const { signV2 } = await import("../src/lib/internalAuth.js");
const { socialRoutes } = await import("../src/routes/social.js");
const { familyRoutes } = await import("../src/routes/family.js");
const { rulesRoutes } = await import("../src/routes/rules.js");
const {
  CONTEXT_LINE_MAX_CHARS,
  CONTEXT_POST_GRACE_MS,
  CONTEXT_POST_WINDOW_MS,
  decryptSocialContext,
  encryptSocialContext,
  isSocialMonitoringAppEnabled,
  issueContextReceipt,
  isWithinPostContextWindow,
  mergeSocialContext,
  SocialContextUploadSchema,
  socialMessageContextEnabled,
  verifyContextReceipt,
} = await import("../src/lib/socialMessageContext.js");

const DEVICE_SECRET = "dev-secret-item7-abcdef0123456789";
const OTHER_DEVICE_SECRET = "other-device-secret-9876543210abcd";
const VAULT_KEY = Buffer.alloc(32, 9).toString("base64");
const CHILD = {
  id: "child-1",
  familyId: "fam-1",
  displayName: "Tariq",
  birthYear: 2014,
  family: { timezone: "Asia/Dubai", region: "AE" },
  ruleSet: { socialMonitoring: { whatsapp: true, instagram: true, twitter: true } },
};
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

function sqlText(strings: TemplateStringsArray): string {
  return Array.isArray(strings) ? strings.join("?") : String(strings);
}

describe("#1305 item 7 — opaque receipt & 3-before / 3-after message context (ADR-0053)", () => {
  const prevEnv = { ...process.env };

  beforeEach(() => {
    resetPrismaMock();
    redisHolder.current = new MockRedis();
    publishFamilyEventMock.mockClear();
    publishJsonMock.mockClear();
    process.env.VAULT_KEY = VAULT_KEY;
    process.env.OSRA_DEPLOYMENT_SCOPE = "staging";
    process.env.SOCIAL_MESSAGE_CONTEXT_ENABLED = "true";
    delete process.env.AI_ENGINE_URL;
    delete process.env.OSRA_STAGING_AI_ALL_CHILDREN;
    delete process.env.OSRA_STAGING_QA_ANALYZER_ENABLED;

    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id?: string } }) => {
      if (where?.id === DEVICE.id) return DEVICE;
      if (where?.id === OTHER_DEVICE.id) return OTHER_DEVICE;
      return null;
    });
    prismaMock.device.findMany.mockResolvedValue([DEVICE]);
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.family.findUnique.mockResolvedValue({ id: CHILD.familyId, region: "AE", planTier: "pro" });
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: CHILD.familyId, role: "owner", displayName: "Parent" });
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      id: "rs-1",
      childId: CHILD.id,
      dailyLimitMinutes: 180,
      weekendLimitMinutes: 300,
      bedtimeStart: "21:00",
      bedtimeEnd: "07:00",
      schoolHoursStart: "08:00",
      schoolHoursEnd: "15:00",
      schoolDays: [1, 2, 3, 4, 5],
      blockedCategories: [],
      allowedDomains: [],
      blockedDomains: [],
      safeSearchEnforced: true,
      youtubeRestrictedMode: "strict",
      appRules: [],
      routines: [],
      appGroupRules: [],
      alwaysAllowedApps: [],
      bonusMinutesToday: 0,
      socialMonitoring: { whatsapp: true, instagram: true, twitter: true },
      contactAllowlist: [],
      rulesVersion: 1,
      updatedAt: new Date(),
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1",
      childId: CHILD.id,
      parentId: "parent-1",
      method: "email",
      jurisdiction: "AE",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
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

  // Mutant: checking only SOCIAL_MESSAGE_CONTEXT_ENABLED without OSRA_DEPLOYMENT_SCOPE === "staging"
  // would issue receipts or accept context writes in missing/unknown/production deployment scopes.
  it("enforces off / missing / unknown / production / staging deployment-scope matrix on both scan and context routes", async () => {
    const cases: Array<{
      label: string;
      scope: string | undefined;
      flag: string | undefined;
      expectedEnabled: boolean;
    }> = [
      { label: "flag unset in staging", scope: "staging", flag: undefined, expectedEnabled: false },
      { label: "flag false in staging", scope: "staging", flag: "false", expectedEnabled: false },
      { label: "flag 1 (not true) in staging", scope: "staging", flag: "1", expectedEnabled: false },
      { label: "missing scope with flag true", scope: undefined, flag: "true", expectedEnabled: false },
      { label: "empty scope with flag true", scope: "", flag: "true", expectedEnabled: false },
      { label: "production scope with flag true", scope: "production", flag: "true", expectedEnabled: false },
      { label: "loadtest scope with flag true", scope: "loadtest", flag: "true", expectedEnabled: false },
      { label: "unknown scope with flag true", scope: "dev", flag: "true", expectedEnabled: false },
      { label: "case-mismatched STAGING scope with flag true", scope: "STAGING", flag: "true", expectedEnabled: false },
      { label: "verified staging scope with flag true", scope: "staging", flag: "true", expectedEnabled: true },
    ];

    const app = await buildApp(socialRoutes, "/v1/social");
    const createdAt = new Date(Date.now() - 10_000);
    prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray) => {
      const sql = sqlText(strings);
      if (sql.includes('FROM "Child"')) {
        return [{ id: CHILD.id, familyId: CHILD.familyId, region: "AE" }];
      }
      return [{ id: "se-flagged-1", childId: CHILD.id, app: "whatsapp", contextCipher: null, createdAt }];
    });
    prismaMock.socialEvent.update.mockResolvedValue({ id: "se-flagged-1" });

    for (const c of cases) {
      if (c.scope === undefined) delete process.env.OSRA_DEPLOYMENT_SCOPE;
      else process.env.OSRA_DEPLOYMENT_SCOPE = c.scope;
      if (c.flag === undefined) delete process.env.SOCIAL_MESSAGE_CONTEXT_ENABLED;
      else process.env.SOCIAL_MESSAGE_CONTEXT_ENABLED = c.flag;

      expect(socialMessageContextEnabled(), c.label).toBe(c.expectedEnabled);
      prismaMock.socialEvent.update.mockClear();

      const signedScan = signBody({
        childId: CHILD.id,
        deviceId: DEVICE.id,
        app: "whatsapp",
        contact: "Peer",
        text: FLAGGED_TEXT,
      });
      const scanRes = await app.inject({ method: "POST", url: "/v1/social/scan", headers: signedScan.headers, payload: signedScan.payload });
      expect(scanRes.statusCode, c.label).toBe(200);
      const scanBody = scanRes.json();

      const receipt = issueContextReceipt({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id });
      const signedCtx = signBody({
        deviceId: DEVICE.id,
        receipt,
        before: [{ text: "prior line", direction: "inbound" }],
      });
      const ctxRes = await app.inject({ method: "POST", url: "/v1/social/context", headers: signedCtx.headers, payload: signedCtx.payload });

      if (c.expectedEnabled) {
        expect(typeof scanBody.contextReceipt, c.label).toBe("string");
        expect(ctxRes.statusCode, c.label).toBe(200);
        expect(prismaMock.socialEvent.update, c.label).toHaveBeenCalledTimes(1);
      } else {
        expect(scanBody, c.label).toEqual({ flagged: true, severity: "warning", concernTypes: ["cyberbullying"] });
        expect(scanBody, c.label).not.toHaveProperty("contextReceipt");
        expect(ctxRes.statusCode, c.label).toBe(403);
        expect(ctxRes.json(), c.label).toEqual({ error: "message_context_disabled" });
        expect(prismaMock.socialEvent.update, c.label).not.toHaveBeenCalled();
      }
    }
    await app.close();
  });

  // Mutant: issuing contextReceipt on benign messages (flagged: false) or on an opted-out app fails this test.
  it("issues an opaque device-bound contextReceipt ONLY for concerning verdicts on enabled apps", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");

    const benignSigned = signBody({
      deviceId: DEVICE.id,
      items: [
        { childId: CHILD.id, deviceId: DEVICE.id, app: "whatsapp", contact: "Peer", text: "see you at football practice" },
        { childId: CHILD.id, deviceId: DEVICE.id, app: "whatsapp", contact: "Peer", text: FLAGGED_TEXT },
        { childId: CHILD.id, deviceId: DEVICE.id, app: "snapchat", contact: "Peer", text: FLAGGED_TEXT },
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

    // Opted-out / absent app in socialMonitoring gets NO contextReceipt even when flagged.
    expect(results[2]).toMatchObject({ ok: true, flagged: true, severity: "warning", concernTypes: ["cyberbullying"] });
    expect(results[2]).not.toHaveProperty("contextReceipt");
    await app.close();
  });

  // Mutant: duplicating overlapping before/after updates, exceeding 3+3 lines, leaking message text
  // into Alert.metadata, or failing to publish a realtime refresh breaks this test.
  it("uploads encrypted 3-before + incremental 3-after via receipt and updates existing Alert counts-only", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    let storedCipher: string | null = null;
    const createdAt = new Date(Date.now() - 20_000);
    prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray) => {
      const sql = sqlText(strings);
      if (sql.includes('FROM "Child"')) {
        return [{ id: CHILD.id, familyId: CHILD.familyId, region: "AE" }];
      }
      return [{
        id: "se-flagged-1",
        childId: CHILD.id,
        app: "whatsapp",
        contextCipher: storedCipher,
        createdAt,
      }];
    });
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
      const sql = sqlText(strings);
      seenSql.push(sql);
      await new Promise((r) => setTimeout(r, 10));
      if (sql.includes('FROM "Child"')) {
        return [{ id: CHILD.id, familyId: CHILD.familyId, region: "AE" }];
      }
      return [{
        id: "se-flagged-1",
        childId: CHILD.id,
        app: "whatsapp",
        contextCipher: storedCipher,
        createdAt,
      }];
    });
    prismaMock.socialEvent.update.mockImplementation(async ({ data }: { data: { contextCipher: string } }) => {
      await new Promise((r) => setTimeout(r, 10));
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
    expect(seenSql.filter((s) => /FOR UPDATE OF c/i.test(s))).toHaveLength(2);
    expect(seenSql.filter((s) => /FOR UPDATE OF se/i.test(s))).toHaveLength(2);
    const finalCtx = decryptSocialContext(storedCipher);
    expect(finalCtx.before.map((l) => l.text)).toEqual(["before 1", "before 2", "before 3"]);
    expect(finalCtx.after.map((l) => l.text)).toEqual(["after 1"]);
    await app.close();
  });

  // Deterministic race regression: consent withdrawal holds the shared Child row lock while a
  // queued context upload waits; when withdrawal commits, the queued context write re-reads
  // consent inside the transaction and becomes a complete no-op (428, zero DB/Alert writes).
  // Mutant: checking consent before `$transaction` instead of after locking Child allows the
  // queued context write to commit after withdrawal.
  it("turns a queued context write into a 428 no-op when consent withdrawal wins the shared Child lock", async () => {
    const app = await buildApp(async (instance) => {
      await instance.register(socialRoutes, { prefix: "/v1/social" });
      await instance.register(familyRoutes, { prefix: "/v1/family" });
    }, "");
    let consentRevoked = false;
    let storedCipher: string | null = null;
    const createdAt = new Date(Date.now() - 10_000);
    const lockSql: string[] = [];

    let revokeEnteredLock!: () => void;
    const revokeEntered = new Promise<void>((r) => { revokeEnteredLock = r; });
    let allowRevokeFinish!: () => void;
    const revokeCanFinish = new Promise<void>((r) => { allowRevokeFinish = r; });

    // Shared FIFO lock keyed on acquiring `Child ... FOR UPDATE`.
    let childLockTail = Promise.resolve();
    prismaMock.$transaction.mockImplementation(async (fn: (tx: typeof prismaMock) => Promise<unknown>) => {
      let releaseChildLock: (() => void) | null = null;
      const txProxy = {
        ...prismaMock,
        $queryRaw: vi.fn(async (strings: TemplateStringsArray) => {
          const sql = sqlText(strings);
          lockSql.push(sql);
          if (sql.includes('FROM "Child"') && /FOR UPDATE/i.test(sql)) {
            const waitPrev = childLockTail;
            childLockTail = childLockTail.then(() => new Promise<void>((r) => { releaseChildLock = r; }));
            await waitPrev;
            return [{ id: CHILD.id, familyId: CHILD.familyId, region: "AE" }];
          }
          return [{
            id: "se-flagged-1",
            childId: CHILD.id,
            app: "whatsapp",
            contextCipher: storedCipher,
            createdAt,
          }];
        }),
        consentRecord: {
          ...prismaMock.consentRecord,
          updateMany: vi.fn(async () => {
            revokeEnteredLock();
            await revokeCanFinish;
            consentRevoked = true;
            return { count: 1 };
          }),
          findFirst: vi.fn(async () =>
            consentRevoked
              ? null
              : {
                  id: "consent-1",
                  childId: CHILD.id,
                  parentId: "parent-1",
                  method: "email",
                  jurisdiction: "AE",
                  grantedAt: new Date(),
                  expiresAt: null,
                  revokedAt: null,
                  thirdPartySharing: false,
                },
          ),
        },
      };
      try {
        return await fn(txProxy as unknown as typeof prismaMock);
      } finally {
        releaseChildLock?.();
      }
    });
    prismaMock.socialEvent.update.mockImplementation(async ({ data }: { data: { contextCipher: string } }) => {
      storedCipher = data.contextCipher;
      return { id: "se-flagged-1", contextCipher: storedCipher };
    });

    const receipt = issueContextReceipt({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id });
    const ctxReq = signBody({
      deviceId: DEVICE.id,
      receipt,
      after: [{ text: "must never commit after withdrawal", direction: "inbound" }],
    });

    // 1. Start consent revocation first; wait until it holds the Child lock.
    const revokePromise = app.inject({
      method: "POST",
      url: `/v1/family/children/${CHILD.id}/consent/revoke`,
      headers: authHeader(app, CHILD.familyId),
    });
    await revokeEntered;

    // 2. While revocation holds the Child lock (and consent is STILL active before revoke finishes),
    //    dispatch the queued context write; it must block behind the same Child lock.
    const ctxPromise = app.inject({
      method: "POST",
      url: "/v1/social/context",
      headers: ctxReq.headers,
      payload: ctxReq.payload,
    });
    await new Promise((r) => setTimeout(r, 20));

    // 3. Let withdrawal finish & release the Child lock.
    allowRevokeFinish();
    const [revokeRes, ctxRes] = await Promise.all([revokePromise, ctxPromise]);

    expect(revokeRes.statusCode).toBe(200);
    expect(ctxRes.statusCode).toBe(428);
    expect(ctxRes.json()).toEqual({ error: "parental_consent_required", childId: CHILD.id });
    expect(storedCipher).toBeNull();
    expect(prismaMock.socialEvent.update).not.toHaveBeenCalled();
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
    expect(lockSql.filter((s) => s.includes('FROM "Child"') && /FOR UPDATE/i.test(s))).toHaveLength(2);
    await app.close();
  });

  // Deterministic race regression: app opt-out via PATCH /v1/rules/:childId holds the shared Child
  // lock while a queued context upload waits; when opt-out commits, the queued context write re-reads
  // RuleSet.socialMonitoring inside the transaction and becomes a complete no-op (403, zero writes).
  // Mutant: omitting the transactional RuleSet.socialMonitoring check lets a queued WhatsApp context
  // write commit after WhatsApp monitoring was turned off.
  it("turns a queued context write into a 403 no-op when per-app socialMonitoring opt-out wins the shared Child lock", async () => {
    const app = await buildApp(async (instance) => {
      await instance.register(socialRoutes, { prefix: "/v1/social" });
      await instance.register(rulesRoutes, { prefix: "/v1/rules" });
    }, "");
    let currentSocialMonitoring: Record<string, boolean> = { whatsapp: true, instagram: true };
    let storedCipher: string | null = null;
    const createdAt = new Date(Date.now() - 10_000);
    const lockSql: string[] = [];

    let optOutEnteredLock!: () => void;
    const optOutEntered = new Promise<void>((r) => { optOutEnteredLock = r; });
    let allowOptOutFinish!: () => void;
    const optOutCanFinish = new Promise<void>((r) => { allowOptOutFinish = r; });

    const makeRuleSetRow = () => ({
      id: "rs-1",
      childId: CHILD.id,
      dailyLimitMinutes: 180,
      weekendLimitMinutes: 300,
      bedtimeStart: "21:00",
      bedtimeEnd: "07:00",
      schoolHoursStart: "08:00",
      schoolHoursEnd: "15:00",
      schoolDays: [1, 2, 3, 4, 5],
      blockedCategories: [],
      allowedDomains: [],
      blockedDomains: [],
      safeSearchEnforced: true,
      youtubeRestrictedMode: "strict",
      appRules: [],
      routines: [],
      appGroupRules: [],
      alwaysAllowedApps: [],
      bonusMinutesToday: 0,
      socialMonitoring: { ...currentSocialMonitoring },
      contactAllowlist: [],
      rulesVersion: 2,
      updatedAt: new Date(),
    });

    let childLockTail = Promise.resolve();
    prismaMock.$transaction.mockImplementation(async (fn: (tx: typeof prismaMock) => Promise<unknown>) => {
      let releaseChildLock: (() => void) | null = null;
      const txProxy = {
        ...prismaMock,
        $queryRaw: vi.fn(async (strings: TemplateStringsArray) => {
          const sql = sqlText(strings);
          lockSql.push(sql);
          if (sql.includes('FROM "Child"') && /FOR UPDATE/i.test(sql)) {
            const waitPrev = childLockTail;
            childLockTail = childLockTail.then(() => new Promise<void>((r) => { releaseChildLock = r; }));
            await waitPrev;
            return [{ id: CHILD.id, familyId: CHILD.familyId, region: "AE" }];
          }
          return [{
            id: "se-flagged-1",
            childId: CHILD.id,
            app: "whatsapp",
            contextCipher: storedCipher,
            createdAt,
          }];
        }),
        ruleSet: {
          ...prismaMock.ruleSet,
          findUnique: vi.fn(async () => makeRuleSetRow()),
          upsert: vi.fn(async ({ update }: { update: { socialMonitoring: Record<string, boolean> } }) => {
            optOutEnteredLock();
            await optOutCanFinish;
            currentSocialMonitoring = { ...update.socialMonitoring };
            return makeRuleSetRow();
          }),
        },
      };
      try {
        return await fn(txProxy as unknown as typeof prismaMock);
      } finally {
        releaseChildLock?.();
      }
    });
    prismaMock.socialEvent.update.mockImplementation(async ({ data }: { data: { contextCipher: string } }) => {
      storedCipher = data.contextCipher;
      return { id: "se-flagged-1", contextCipher: storedCipher };
    });

    const receipt = issueContextReceipt({ eventId: "se-flagged-1", childId: CHILD.id, deviceId: DEVICE.id });
    const ctxReq = signBody({
      deviceId: DEVICE.id,
      receipt,
      after: [{ text: "must never commit after whatsapp opt-out", direction: "inbound" }],
    });

    // 1. Start PATCH /v1/rules/:childId turning whatsapp OFF; wait until it holds the Child lock.
    const patchPromise = app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: { socialMonitoring: { whatsapp: false, instagram: true } },
    });
    await optOutEntered;

    // 2. While PATCH holds the Child lock (and whatsapp is STILL true before PATCH commits),
    //    dispatch the queued WhatsApp context write.
    const ctxPromise = app.inject({
      method: "POST",
      url: "/v1/social/context",
      headers: ctxReq.headers,
      payload: ctxReq.payload,
    });
    await new Promise((r) => setTimeout(r, 20));

    // 3. Let opt-out commit & release the Child lock.
    allowOptOutFinish();
    const [patchRes, ctxRes] = await Promise.all([patchPromise, ctxPromise]);

    expect(patchRes.statusCode).toBe(200);
    expect(ctxRes.statusCode).toBe(403);
    expect(ctxRes.json()).toEqual({ error: "social_monitoring_disabled" });
    expect(storedCipher).toBeNull();
    expect(prismaMock.socialEvent.update).not.toHaveBeenCalled();
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
    expect(lockSql.filter((s) => s.includes('FROM "Child"') && /FOR UPDATE/i.test(s))).toHaveLength(2);
    await app.close();
  });

  // Mutant: skipping receipt signature check, device binding check, expiry check, or consent gate (428)
  // would accept forged, replayed-on-other-device, expired, or post-withdrawal context.
  it("rejects tampered, cross-device, expired receipts and revoked consent", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    const createdAt = new Date(Date.now() - 10_000);
    prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray) => {
      const sql = sqlText(strings);
      if (sql.includes('FROM "Child"')) {
        return [{ id: CHILD.id, familyId: CHILD.familyId, region: "AE" }];
      }
      return [{ id: "se-flagged-1", childId: CHILD.id, app: "whatsapp", contextCipher: null, createdAt }];
    });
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

  it("caps long context lines, checks window bounds, and enforces fail-closed app monitoring lookup", () => {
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

    // Fail-closed app eligibility checks (including twitter/x precedence).
    expect(isSocialMonitoringAppEnabled(null, "whatsapp")).toBe(false);
    expect(isSocialMonitoringAppEnabled({}, "whatsapp")).toBe(false);
    expect(isSocialMonitoringAppEnabled({ whatsapp: false }, "whatsapp")).toBe(false);
    expect(isSocialMonitoringAppEnabled({ whatsapp: true }, "WhatsApp")).toBe(true);
    expect(isSocialMonitoringAppEnabled({ x: true }, "twitter")).toBe(true);
    expect(isSocialMonitoringAppEnabled({ x: true, twitter: false }, "twitter")).toBe(false);
    expect(isSocialMonitoringAppEnabled({ twitter: false, x: true }, "x")).toBe(false);
  });

  it("preserves explicit unknown direction and rejects an unsupported direction", () => {
    // Mutant: mapping unknown to inbound/outbound invents direction; dropping it loses the neutral context line.
    const parsed = SocialContextUploadSchema.safeParse({
      deviceId: DEVICE.id,
      receipt: "receipt-unknown-direction",
      before: [{ text: "neutral context", direction: "unknown" }],
      after: [],
    });
    expect(parsed.success).toBe(true);
    if (!parsed.success) return;

    const roundTrip = decryptSocialContext(encryptSocialContext({ before: parsed.data.before ?? [], after: [] }));
    expect(roundTrip.before).toEqual([{ text: "neutral context", direction: "unknown" }]);
    expect(SocialContextUploadSchema.safeParse({
      deviceId: DEVICE.id,
      receipt: "receipt-unknown-direction",
      before: [{ text: "invalid", direction: "sideways" }],
    }).success).toBe(false);
  });
});
