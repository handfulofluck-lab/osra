import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import argon2 from "argon2";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

const fakeRedisStore = new Map<string, string>();
const fakeRedisSets = new Map<string, Set<string>>();

const fakeRedis = {
  get: vi.fn(async (key: string) => fakeRedisStore.get(key) ?? null),
  set: vi.fn(async (key: string, value: string, ...args: unknown[]) => {
    const hasNx = args.includes("NX");
    if (hasNx && fakeRedisStore.has(key)) return null;
    fakeRedisStore.set(key, value);
    return "OK";
  }),
  incr: vi.fn(async (key: string) => {
    const next = Number(fakeRedisStore.get(key) ?? "0") + 1;
    fakeRedisStore.set(key, String(next));
    return next;
  }),
  incrby: vi.fn(async (key: string, delta: number) => {
    const next = Number(fakeRedisStore.get(key) ?? "0") + delta;
    fakeRedisStore.set(key, String(next));
    return next;
  }),
  expire: vi.fn(async () => 1),
  del: vi.fn(async (key: string) => (fakeRedisStore.delete(key) ? 1 : 0)),
  sadd: vi.fn(async (key: string, member: string) => {
    const s = fakeRedisSets.get(key) ?? new Set<string>();
    s.add(member);
    fakeRedisSets.set(key, s);
    return 1;
  }),
  smembers: vi.fn(async (key: string) => [...(fakeRedisSets.get(key) ?? new Set<string>())]),
  srem: vi.fn(async (key: string, member: string) => {
    const s = fakeRedisSets.get(key);
    return s?.delete(member) ? 1 : 0;
  }),
  eval: vi.fn(async (_script: string, _numKeys: number, key: string) => {
    const v = fakeRedisStore.get(key) ?? null;
    if (v !== null) fakeRedisStore.delete(key);
    return v;
  }),
  publish: vi.fn(async () => 1),
};

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", () => ({
  getRedis: () => fakeRedis,
  publishJson: vi.fn(async () => undefined),
  getJson: vi.fn(async (key: string) => {
    const raw = fakeRedisStore.get(key);
    return raw ? JSON.parse(raw) : null;
  }),
  setJson: vi.fn(async (key: string, obj: unknown) => {
    fakeRedisStore.set(key, JSON.stringify(obj));
  }),
  setJsonNx: vi.fn(async (key: string, obj: unknown) => {
    if (fakeRedisStore.has(key)) return false;
    fakeRedisStore.set(key, JSON.stringify(obj));
    return true;
  }),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

import { authRoutes } from "../src/routes/auth.js";
import { setEmailSender, type EmailMessage, type EmailSender } from "../src/lib/email/index.js";
import {
  DisabledSmsSender,
  setSmsSender,
  type SmsMessage,
  type SmsResult,
  type SmsSender,
} from "../src/lib/sms/index.js";
import * as phoneMfaLib from "../src/lib/phoneMfa.js";
import {
  claimSmsSendQuotas,
  computePhoneChallengeDigest,
  isAllowedSmsCountry,
  PHONE_MFA_FALLBACK_MAX_ENTRIES,
  releaseSmsCooldown,
  resetPhoneMfaFallbackState,
  verifyPhoneChallengeDigest,
} from "../src/lib/phoneMfa.js";
import { generateTotpSecret, totpAtCounter } from "../src/lib/totp.js";
import { formatRecoveryCode, generateRecoveryCodeBatch, hashRecoveryCode } from "../src/lib/mfaRecovery.js";
import { publishFamilyEvent } from "../src/realtime/gateway.js";

class CaptureEmailSender implements EmailSender {
  readonly name = "capture-email";
  sent: EmailMessage[] = [];
  async send(message: EmailMessage) {
    this.sent.push(message);
    return { ok: true as const, id: `em-${this.sent.length}` };
  }
}

class CaptureSmsSender implements SmsSender {
  readonly name = "capture-sms";
  sent: SmsMessage[] = [];
  constructor(private readonly respond: (msg: SmsMessage) => SmsResult = () => ({ status: "accepted", messageId: "sms-1" })) {}
  async send(message: SmsMessage): Promise<SmsResult> {
    this.sent.push(message);
    return this.respond(message);
  }
}

function extractSixDigitCode(body: string): string {
  const m = /\b(\d{6})\b/.exec(body);
  if (!m) throw new Error(`No 6-digit code in SMS body: ${body}`);
  return m[1];
}

interface StoredChallenge {
  id: string;
  parentId: string;
  purpose: string;
  targetPhone: string;
  codeDigest: string;
  expiresAt: Date;
  attempts: number;
  lockedAt: Date | null;
  usedAt: Date | null;
  invalidatedAt: Date | null;
  createdAt: Date;
}

describe("Item 13 (ADR-0052): parent phone verification & phone-code (SMS) 2FA", () => {
  let passwordHash: string;
  let challenges: Map<string, StoredChallenge>;

  const wireChallengeStore = () => {
    challenges = new Map<string, StoredChallenge>();
    prismaMock.phoneVerificationChallenge.create.mockImplementation(
      async ({ data }: { data: Omit<StoredChallenge, "attempts" | "lockedAt" | "usedAt" | "invalidatedAt" | "createdAt"> }) => {
        const row: StoredChallenge = {
          ...data,
          attempts: 0,
          lockedAt: null,
          usedAt: null,
          invalidatedAt: null,
          createdAt: new Date(),
        };
        challenges.set(row.id, row);
        return row;
      },
    );
    prismaMock.phoneVerificationChallenge.findUnique.mockImplementation(
      async ({ where }: { where: { id: string } }) => challenges.get(where.id) ?? null,
    );
    prismaMock.phoneVerificationChallenge.update.mockImplementation(
      async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
        const row = challenges.get(where.id);
        if (!row) throw new Error("not found");
        if ((data.attempts as { increment?: number } | undefined)?.increment) {
          row.attempts += (data.attempts as { increment: number }).increment;
        }
        if ("lockedAt" in data) row.lockedAt = data.lockedAt as Date | null;
        if ("usedAt" in data) row.usedAt = data.usedAt as Date | null;
        if ("invalidatedAt" in data) row.invalidatedAt = data.invalidatedAt as Date | null;
        return row;
      },
    );
    prismaMock.phoneVerificationChallenge.updateMany.mockImplementation(
      async ({ where, data }: { where: Record<string, unknown>; data: Record<string, unknown> }) => {
        let count = 0;
        for (const row of challenges.values()) {
          if (where.id && row.id !== where.id) continue;
          if (where.parentId && row.parentId !== where.parentId) continue;
          if (where.purpose && row.purpose !== where.purpose) continue;
          if (where.usedAt === null && row.usedAt !== null) continue;
          if (where.lockedAt === null && row.lockedAt !== null) continue;
          if (where.invalidatedAt === null && row.invalidatedAt !== null) continue;
          const attemptsFilter = where.attempts as { lt?: number; gte?: number } | undefined;
          if (attemptsFilter?.lt !== undefined && !(row.attempts < attemptsFilter.lt)) continue;
          if (attemptsFilter?.gte !== undefined && !(row.attempts >= attemptsFilter.gte)) continue;
          if ((where.expiresAt as { gt?: Date } | undefined)?.gt && row.expiresAt <= (where.expiresAt as { gt: Date }).gt) {
            continue;
          }
          if ((data.attempts as { increment?: number } | undefined)?.increment) {
            row.attempts += (data.attempts as { increment: number }).increment;
          }
          if ("lockedAt" in data) row.lockedAt = data.lockedAt as Date | null;
          if ("usedAt" in data) row.usedAt = data.usedAt as Date | null;
          if ("invalidatedAt" in data) row.invalidatedAt = data.invalidatedAt as Date | null;
          count += 1;
        }
        return { count };
      },
    );
  };

  beforeEach(async () => {
    resetPrismaMock();
    resetPhoneMfaFallbackState();
    wireChallengeStore();
    fakeRedisStore.clear();
    fakeRedisSets.clear();
    fakeRedis.get.mockReset();
    fakeRedis.set.mockReset();
    fakeRedis.incr.mockReset();
    fakeRedis.incrby.mockReset();
    fakeRedis.expire.mockReset();
    fakeRedis.del.mockReset();
    fakeRedis.get.mockImplementation(async (key: string) => fakeRedisStore.get(key) ?? null);
    fakeRedis.set.mockImplementation(async (key: string, value: string, ...args: unknown[]) => {
      const hasNx = args.includes("NX");
      if (hasNx && fakeRedisStore.has(key)) return null;
      fakeRedisStore.set(key, value);
      return "OK";
    });
    fakeRedis.incr.mockImplementation(async (key: string) => {
      const next = Number(fakeRedisStore.get(key) ?? "0") + 1;
      fakeRedisStore.set(key, String(next));
      return next;
    });
    fakeRedis.incrby.mockImplementation(async (key: string, delta: number) => {
      const next = Number(fakeRedisStore.get(key) ?? "0") + delta;
      fakeRedisStore.set(key, String(next));
      return next;
    });
    fakeRedis.expire.mockImplementation(async () => 1);
    fakeRedis.del.mockImplementation(async (key: string) => (fakeRedisStore.delete(key) ? 1 : 0));
    vi.mocked(publishFamilyEvent).mockClear();
    setSmsSender(null);
    setEmailSender(null);
    process.env.SMS_CODE_HMAC_SECRET = "test-sms-hmac-pepper-0123456789";
    delete process.env.SMS_ALLOWED_COUNTRIES;
    delete process.env.SMS_2FA_PARENT_DAILY_CAP;
    delete process.env.SMS_2FA_GLOBAL_DAILY_CAP;
    delete process.env.SMS_2FA_SPIKE_THRESHOLD;
    delete process.env.SMS_2FA_ACCOUNT_MAX_ATTEMPTS;
    passwordHash ??= await argon2.hash("CorrectHorseBatteryStaple1!");
  });

  afterEach(() => {
    setSmsSender(null);
    setEmailSender(null);
  });

  /**
   * Mutant: hash only the 6-digit code (drop challengeId/parentId/purpose/targetPhone or secret)
   * -> cross-challenge digest replay succeeds and breaks binding assertions below.
   */
  it("binds keyed HMAC digest to challengeId, parentId, purpose, targetPhone and server secret", () => {
    const base = {
      challengeId: "ch-1",
      parentId: "p-1",
      purpose: "login" as const,
      targetPhone: "+971501112233",
      code: "123456",
    };
    const digest = computePhoneChallengeDigest(base);
    expect(digest).toMatch(/^[0-9a-f]{64}$/);
    expect(digest).not.toContain("123456");
    expect(verifyPhoneChallengeDigest(digest, base)).toBe(true);
    expect(verifyPhoneChallengeDigest(digest, { ...base, code: "123457" })).toBe(false);
    expect(verifyPhoneChallengeDigest(digest, { ...base, challengeId: "ch-2" })).toBe(false);
    expect(verifyPhoneChallengeDigest(digest, { ...base, parentId: "p-2" })).toBe(false);
    expect(verifyPhoneChallengeDigest(digest, { ...base, purpose: "link_phone" })).toBe(false);
    expect(verifyPhoneChallengeDigest(digest, { ...base, targetPhone: "+971509998877" })).toBe(false);
    expect(
      verifyPhoneChallengeDigest(digest, base, { SMS_CODE_HMAC_SECRET: "different-secret" }),
    ).toBe(false);
    expect(() =>
      computePhoneChallengeDigest(base, { NODE_ENV: "production" }),
    ).toThrow(/SMS_CODE_HMAC_SECRET/);
    expect(isAllowedSmsCountry("+971501112233")).toBe(true);
    expect(isAllowedSmsCountry("+850191234567")).toBe(false);
  });

  /**
   * Mutant: allow disallowed country or leak raw code/full phone in responses/logs, or keep older
   * challenge valid after resend.
   */
  it("links a phone with start + confirm, enforces country allow-list, masks phone, and invalidates prior challenge on resend", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const sms = new CaptureSmsSender();
    setSmsSender(sms);

    const parentRow = {
      id: "parent-1",
      familyId: "fam-1",
      email: "mom@example.invalid",
      passwordHash,
      displayName: "Mom",
      role: "owner",
      mfaEnabled: false,
      mfaSecret: null,
      phoneNumber: null as string | null,
      phoneVerifiedAt: null as Date | null,
      mfaSmsEnabled: false,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockImplementation(async () => parentRow);
    prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      Object.assign(parentRow, data);
      return parentRow;
    });

    // Disallowed country prefix rejected BEFORE any SMS send or challenge write.
    const badCountry = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app),
      payload: { phoneNumber: "+850191234567" },
    });
    expect(badCountry.statusCode).toBe(400);
    expect(badCountry.json().error).toBe("phone_country_not_allowed");
    expect(sms.sent).toHaveLength(0);

    // Valid UAE E.164 link start.
    const start1 = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app),
      payload: { phoneNumber: "+971 50-111-2233" },
    });
    expect(start1.statusCode).toBe(200);
    expect(sms.sent).toHaveLength(1);
    expect(sms.sent[0].to).toBe("+971501112233");
    const code1 = extractSixDigitCode(sms.sent[0].body);
    const bodyStr1 = start1.body;
    expect(bodyStr1).not.toContain(code1);
    expect(bodyStr1).not.toContain("501112233");
    expect(start1.json().maskedPhone).toBe("***33");

    // Second start inside 60s -> 429 cooldown.
    const tooSoon = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app),
      payload: { phoneNumber: "+971501112233" },
    });
    expect(tooSoon.statusCode).toBe(429);
    expect(tooSoon.json().error).toBe("sms_cooldown_active");

    // Clear cooldown to simulate >60s resend -> invalidates first challenge!
    fakeRedisStore.delete("sms:2fa:cooldown:parent-1:link_phone");
    const start2 = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app),
      payload: { phoneNumber: "+971501112233" },
    });
    expect(start2.statusCode).toBe(200);
    const code2 = extractSixDigitCode(sms.sent[1].body);

    // First challenge is now invalidated and refused even with code1.
    const oldConfirm = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/confirm",
      headers: authHeader(app),
      payload: { challengeId: start1.json().challengeId, code: code1 },
    });
    expect(oldConfirm.statusCode).toBe(401);

    // Second challenge confirms and verifies the phone.
    const confirm = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/confirm",
      headers: authHeader(app),
      payload: { challengeId: start2.json().challengeId, code: code2 },
    });
    expect(confirm.statusCode).toBe(200);
    expect(confirm.json()).toMatchObject({ ok: true, phoneVerified: true, maskedPhone: "***33", sessionsRevoked: false });
    expect(parentRow.phoneNumber).toBe("+971501112233");
    expect(parentRow.phoneVerifiedAt).toBeInstanceOf(Date);

    // Status exposes masked phone only.
    const status = await app.inject({
      method: "GET",
      url: "/v1/auth/mfa/status",
      headers: authHeader(app),
    });
    expect(status.statusCode).toBe(200);
    expect(status.json()).toEqual({
      mfaEnabled: false,
      totpEnabled: false,
      mfaSmsEnabled: false,
      phoneVerified: true,
      maskedPhone: "***33",
      otpChannel: "sms",
    });
    expect(status.body).not.toContain("501112233");

    await app.close();
  });

  /**
   * Mutant: allow changing a verified phone without re-auth, skip old-phone/email notices, or skip session revocation.
   */
  it("requires re-auth on phone change, notifies old phone + email, and revokes sessions", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const sms = new CaptureSmsSender();
    const email = new CaptureEmailSender();
    setSmsSender(sms);
    setEmailSender(email);

    const parentRow = {
      id: "parent-1",
      familyId: "fam-1",
      email: "mom@example.invalid",
      passwordHash,
      displayName: "Mom",
      role: "owner",
      mfaEnabled: false,
      mfaSecret: null,
      phoneNumber: "+971501112233",
      phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
      mfaSmsEnabled: false,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockImplementation(async () => parentRow);
    prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      if ((data.sessionVersion as { increment?: number } | undefined)?.increment) {
        parentRow.sessionVersion += (data.sessionVersion as { increment: number }).increment;
      }
      if ("phoneNumber" in data) parentRow.phoneNumber = data.phoneNumber as string;
      if ("phoneVerifiedAt" in data) parentRow.phoneVerifiedAt = data.phoneVerifiedAt as Date;
      return parentRow;
    });
    prismaMock.parentPushToken.deleteMany.mockResolvedValue({ count: 1 });

    // One real session for the whole flow, signed once before the change. `authHeader()` signs a new token on every
    // call, without a version, so its outcome depended on the second it was signed in (osra-security#140).
    const signed = (claims: { sv?: number; iat?: number }) => ({
      authorization: `Bearer ${app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", ...claims })}`,
    });
    const beforeChange = signed({ sv: 0 });
    const legacyBeforeChange = signed({ iat: Math.floor(Date.now() / 1000) - 60 });

    // Without password -> 401 reauth_required, zero SMS sent.
    const noReauth = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: beforeChange,
      payload: { phoneNumber: "+971509998877" },
    });
    expect(noReauth.statusCode).toBe(401);
    expect(noReauth.json().error).toBe("reauth_required");
    expect(sms.sent).toHaveLength(0);

    // With password -> sends code to NEW phone.
    const startChange = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: beforeChange,
      payload: { phoneNumber: "+971509998877", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(startChange.statusCode).toBe(200);
    expect(startChange.json().purpose).toBe("change_phone");
    expect(sms.sent[0].to).toBe("+971509998877");
    const newCode = extractSixDigitCode(sms.sent[0].body);

    // Confirm -> updates phone, bumps sessionVersion, retires push tokens, sends notice to OLD phone + email.
    const confirmChange = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/confirm",
      headers: beforeChange,
      payload: { challengeId: startChange.json().challengeId, code: newCode },
    });
    expect(confirmChange.statusCode).toBe(200);
    expect(confirmChange.json()).toMatchObject({ ok: true, maskedPhone: "***77", sessionsRevoked: true });
    expect(parentRow.sessionVersion).toBe(1);
    expect(sms.sent).toHaveLength(2);
    expect(sms.sent[1].to).toBe("+971501112233"); // old phone notified
    expect(email.sent).toHaveLength(1);
    expect(email.sent[0].to).toBe("mom@example.invalid");
    expect(email.sent[0].text).toContain("***77");
    expect(email.sent[0].text).not.toContain("509998877");
    expect(prismaMock.parentPushToken.deleteMany).toHaveBeenCalledWith({
      where: { parentId: "parent-1", sessionVersion: { lt: 1 } },
    });
    expect(publishFamilyEvent).toHaveBeenCalledWith(
      "fam-1",
      expect.objectContaining({ type: "session_revoked" }),
    );
    // The session from before the change (sv=0) is refused immediately after /phone/confirm (#1252), and so is a
    // token from before sessions carried a version. A session of the new version works.
    const statusWith = async (headers: { authorization: string }) =>
      (await app.inject({ method: "GET", url: "/v1/auth/mfa/status", headers })).statusCode;
    expect(await statusWith(beforeChange)).toBe(401);
    expect(await statusWith(legacyBeforeChange)).toBe(401);
    expect(await statusWith(signed({ sv: 1 }))).toBe(200);

    await app.close();
  });

  /**
   * Mutant: allow SMS login to bypass enrolled TOTP, or allow password-only SMS enable when TOTP is enrolled.
   */
  it("enforces strict no-downgrade from TOTP on login and factor changes", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const sms = new CaptureSmsSender();
    setSmsSender(sms);
    const totpSecret = generateTotpSecret();

    const totpParent = {
      id: "parent-totp",
      familyId: "fam-1",
      email: "totp@example.invalid",
      passwordHash,
      displayName: "Dad",
      role: "owner",
      mfaEnabled: true,
      mfaSecret: totpSecret,
      phoneNumber: "+971501112233",
      phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
      mfaSmsEnabled: true,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockResolvedValue(totpParent);
    prismaMock.parent.update.mockResolvedValue({ ...totpParent, sessionVersion: 1 });
    prismaMock.parentMfaRecoveryCode.count.mockResolvedValue(5);
    prismaMock.parentPushToken.deleteMany.mockResolvedValue({ count: 0 });

    // Login with correct password + NO TOTP code MUST refuse with `mfa_required` and send ZERO SMS.
    const loginNoTotp = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "totp@example.invalid", password: "CorrectHorseBatteryStaple1!", factor: "sms" },
    });
    expect(loginNoTotp.statusCode).toBe(401);
    expect(loginNoTotp.json().error).toBe("mfa_required");
    expect(sms.sent).toHaveLength(0);

    // Password alone cannot enable/disable SMS or change phone when TOTP is enrolled.
    const enableWithPwOnly = await app.inject({
      method: "POST",
      url: "/v1/auth/mfa/sms/enable",
      headers: authHeader(app, "fam-1", "parent-totp"),
      payload: { password: "CorrectHorseBatteryStaple1!" },
    });
    expect(enableWithPwOnly.statusCode).toBe(401);
    expect(enableWithPwOnly.json().error).toBe("totp_reauth_required");

    // With valid TOTP code, disabling SMS succeeds and keeps TOTP `mfaEnabled: true`.
    const totpCode = totpAtCounter(totpSecret, Math.floor(Date.now() / 30_000));
    const disableWithTotp = await app.inject({
      method: "POST",
      url: "/v1/auth/mfa/sms/disable",
      headers: authHeader(app, "fam-1", "parent-totp"),
      payload: { code: totpCode },
    });
    expect(disableWithTotp.statusCode).toBe(200);
    expect(disableWithTotp.json()).toEqual({ ok: true, mfaEnabled: true, mfaSmsEnabled: false });

    await app.close();
  });

  /**
   * Mutant: mint session before SMS verification, send SMS on wrong password, or allow challenge replay.
   */
  it("completes SMS-only 2FA login without leaking tokens before verify and never sends SMS on wrong password", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const sms = new CaptureSmsSender();
    setSmsSender(sms);

    const parentRow = {
      id: "parent-sms",
      familyId: "fam-1",
      email: "sms@example.invalid",
      passwordHash,
      displayName: "Parent",
      role: "owner",
      mfaEnabled: false,
      mfaSecret: null as string | null,
      phoneNumber: "+971501112233",
      phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
      mfaSmsEnabled: false,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockImplementation(async () => parentRow);
    prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      if ((data.sessionVersion as { increment?: number } | undefined)?.increment) {
        parentRow.sessionVersion += (data.sessionVersion as { increment: number }).increment;
      }
      if ("mfaEnabled" in data) parentRow.mfaEnabled = data.mfaEnabled as boolean;
      if ("mfaSmsEnabled" in data) parentRow.mfaSmsEnabled = data.mfaSmsEnabled as boolean;
      return parentRow;
    });
    prismaMock.parentMfaRecoveryCode.count.mockResolvedValue(0);
    prismaMock.parentMfaRecoveryCode.deleteMany.mockResolvedValue({ count: 0 });
    prismaMock.parentMfaRecoveryCode.createMany.mockResolvedValue({ count: 10 });
    prismaMock.parentPushToken.deleteMany.mockResolvedValue({ count: 1 });
    prismaMock.mfaResetRequest.findMany.mockResolvedValue([]);
    prismaMock.mfaResetRequest.updateMany.mockResolvedValue({ count: 0 });

    // Enable SMS 2FA -> revokes sessions, bumps sessionVersion, issues recovery codes for SMS-down recovery.
    const enableRes = await app.inject({
      method: "POST",
      url: "/v1/auth/mfa/sms/enable",
      headers: authHeader(app, "fam-1", "parent-sms"),
      payload: { password: "CorrectHorseBatteryStaple1!" },
    });
    expect(enableRes.statusCode).toBe(200);
    expect(enableRes.json().mfaEnabled).toBe(true);
    expect(enableRes.json().mfaSmsEnabled).toBe(true);
    expect(enableRes.json().recoveryCodes).toHaveLength(10);
    expect(parentRow.sessionVersion).toBe(1);

    // Wrong password MUST NEVER send SMS.
    const badPw = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "sms@example.invalid", password: "WrongPassword123!" },
    });
    expect(badPw.statusCode).toBe(401);
    expect(badPw.json().error).toBe("invalid_credentials");
    expect(sms.sent).toHaveLength(0);

    // Correct password -> 401 mfa_sms_required + challengeId, ZERO token / refreshToken.
    const loginStep1 = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "sms@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(loginStep1.statusCode).toBe(401);
    const j1 = loginStep1.json();
    expect(j1.error).toBe("mfa_sms_required");
    expect(j1.challengeId).toBeTruthy();
    expect(j1.maskedPhone).toBe("***33");
    expect(j1.recoveryOptions).toEqual(["recovery_code", "mfa_reset"]);
    expect(j1.token).toBeUndefined();
    expect(j1.refreshToken).toBeUndefined();
    expect(sms.sent).toHaveLength(1);
    const loginCode = extractSixDigitCode(sms.sent[0].body);

    // Verify challenge -> mints session token + refreshToken.
    const verifyRes = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: j1.challengeId, code: loginCode },
    });
    expect(verifyRes.statusCode).toBe(200);
    expect(verifyRes.json().token).toBeTruthy();
    expect(verifyRes.json().refreshToken).toBeTruthy();

    // Replaying the same spent challenge fails 401.
    const replay = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: j1.challengeId, code: loginCode },
    });
    expect(replay.statusCode).toBe(401);
    expect(replay.json().error).toBe("invalid_or_expired_challenge");

    // osra-security#151: a credential change that commits after this sign-in read the account (and after the
    // code is spent, so the change's own challenge invalidation is too late) must leave it with no session.
    // Mutant: drop the snapshot/version comparison in sms-verify AND mint from the post-spend row instead of the
    // snapshot (each guard alone catches it), and this answers 200 with a fresh session.
    await phoneMfaLib.releaseSmsCooldown("parent-sms", "login"); // a second text right away; the cooldown is not under test
    const loginStep2 = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "sms@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(loginStep2.json().error).toBe("mfa_sms_required");
    const secondCode = extractSixDigitCode(sms.sent.at(-1)!.body);
    let reads = 0;
    prismaMock.parent.findUnique.mockImplementation(async () => {
      const copy = { ...parentRow };
      if (++reads === 1) parentRow.sessionVersion += 1; // the change commits right after the snapshot read
      return copy;
    });
    const raced = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: loginStep2.json().challengeId, code: secondCode },
    });
    expect(raced.statusCode).toBe(401);
    expect(raced.json()).toEqual({ error: "invalid_or_expired_challenge" });

    // osra-security#151 (Codex 7648110141): the challenge carries the version its password check saw. A change
    // that commits after the challenge was created (here without its challenge invalidation, to isolate this
    // guard) leaves the snapshot and the post-spend row agreeing, so only the stored version catches it.
    // Mutant: drop the parentSessionVersion comparison in sms-verify and this answers 200.
    prismaMock.parent.findUnique.mockImplementation(async () => ({ ...parentRow }));
    await phoneMfaLib.releaseSmsCooldown("parent-sms", "login");
    const loginStep3 = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "sms@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(loginStep3.json().error).toBe("mfa_sms_required");
    const thirdCode = extractSixDigitCode(sms.sent.at(-1)!.body);
    parentRow.sessionVersion += 1;
    const afterChange = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: loginStep3.json().challengeId, code: thirdCode },
    });
    expect(afterChange.statusCode).toBe(401);
    expect(afterChange.json()).toEqual({ error: "invalid_or_expired_challenge" });

    // The challenge itself is only created while the row still has the checked version: a change that commits
    // between the password check and the challenge write gets the neutral refusal, and no text is sent.
    // Mutant: drop the locked-version check before the challenge create and a text goes out (sent grows).
    await phoneMfaLib.releaseSmsCooldown("parent-sms", "login");
    const sentBefore = sms.sent.length;
    let emailReads = 0;
    prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { email?: string } }) => {
      const copy = { ...parentRow };
      if (where?.email && ++emailReads === 1) parentRow.sessionVersion += 1; // commits right after the check's read
      return copy;
    });
    const staleLogin = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "sms@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(staleLogin.statusCode).toBe(401);
    expect(staleLogin.json()).toEqual({ error: "invalid_credentials" });
    expect(sms.sent).toHaveLength(sentBefore);

    await app.close();
  });

  /**
   * Mutant: drop challenge lock at 5 attempts or drop account-wide attempt budget across resends.
   */
  it("locks a challenge after 5 wrong codes and enforces account-wide attempt budget across resends", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const sms = new CaptureSmsSender();
    setSmsSender(sms);
    process.env.SMS_2FA_ACCOUNT_MAX_ATTEMPTS = "6";

    const parentRow = {
      id: "parent-brute",
      familyId: "fam-1",
      email: "brute@example.invalid",
      passwordHash,
      displayName: "Parent",
      role: "owner",
      mfaEnabled: true,
      mfaSecret: null,
      phoneNumber: "+971501112233",
      phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
      mfaSmsEnabled: true,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockResolvedValue(parentRow);

    const step1 = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "brute@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    const ch1 = step1.json().challengeId as string;
    const realCode1 = extractSixDigitCode(sms.sent[0].body);
    const wrongCode = realCode1 === "000000" ? "111111" : "000000";

    // 4 wrong guesses -> 401 invalid_code; 5th -> 429 challenge_locked!
    for (let i = 1; i <= 4; i += 1) {
      const r = await app.inject({
        method: "POST",
        url: "/v1/auth/login/sms-verify",
        payload: { challengeId: ch1, code: wrongCode },
      });
      expect(r.statusCode).toBe(401);
    }
    const fifth = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: ch1, code: wrongCode },
    });
    expect(fifth.statusCode).toBe(429);
    expect(fifth.json().error).toBe("challenge_locked");

    // Even the real code on the locked challenge MUST be refused.
    const realAfterLock = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: ch1, code: realCode1 },
    });
    expect(realAfterLock.statusCode).toBe(429);

    // Resend a new challenge (5 account attempts already spent out of 6) -> 1 wrong guess exhausts account budget!
    fakeRedisStore.delete("sms:2fa:cooldown:parent-brute:login");
    const step2 = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "brute@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(step2.statusCode).toBe(401);
    const ch2 = step2.json().challengeId as string;
    const realCode2 = extractSixDigitCode(sms.sent[1].body);
    const wrongCode2 = realCode2 === "999999" ? "888888" : "999999";

    const sixthAccountFail = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: ch2, code: wrongCode2 },
    });
    expect(sixthAccountFail.statusCode).toBe(429);
    expect(sixthAccountFail.json().error).toBe("too_many_attempts");

    // Resending another code cannot replenish attempts while account budget is exhausted.
    fakeRedisStore.delete("sms:2fa:cooldown:parent-brute:login");
    const blockedResend = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "brute@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(blockedResend.statusCode).toBe(429);
    expect(blockedResend.json().error).toBe("too_many_attempts");

    await app.close();
  });

  /**
   * Mutant: skip per-parent daily cap on login, skip global cap, skip spike warning, or leak raw phone on spike.
   */
  it("enforces per-parent daily cap (incl. login), global daily cap, and emits PII-free spike warning", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const sms = new CaptureSmsSender();
    setSmsSender(sms);
    process.env.SMS_2FA_PARENT_DAILY_CAP = "2";
    process.env.SMS_2FA_GLOBAL_DAILY_CAP = "5";
    process.env.SMS_2FA_SPIKE_THRESHOLD = "5";

    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    try {
      const makeParent = (id: string, email: string, phoneNumber: string) => ({
        id,
        familyId: "fam-1",
        email,
        passwordHash,
        displayName: id,
        role: "owner",
        mfaEnabled: true,
        mfaSecret: null,
        phoneNumber,
        phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
        mfaSmsEnabled: true,
        sessionVersion: 0,
      });

      const p1 = makeParent("p-cap-1", "p1@example.invalid", "+971501112233");
      prismaMock.parent.findUnique.mockResolvedValue(p1);

      // 2 login sends consume p1's daily cap=2.
      for (let i = 0; i < 2; i += 1) {
        fakeRedisStore.delete("sms:2fa:cooldown:p-cap-1:login");
        const r = await app.inject({
          method: "POST",
          url: "/v1/auth/login",
          payload: { email: "p1@example.invalid", password: "CorrectHorseBatteryStaple1!" },
        });
        expect(r.statusCode).toBe(401);
        expect(r.json().error).toBe("mfa_sms_required");
      }
      // 3rd login send hits per-parent daily cap.
      fakeRedisStore.delete("sms:2fa:cooldown:p-cap-1:login");
      const thirdP1 = await app.inject({
        method: "POST",
        url: "/v1/auth/login",
        payload: { email: "p1@example.invalid", password: "CorrectHorseBatteryStaple1!" },
      });
      expect(thirdP1.statusCode).toBe(429);
      expect(thirdP1.json().error).toBe("sms_daily_limit_reached");

      // Other parents push global daily count to 5 (triggering spike threshold=5), then 6th hits global cap.
      for (const [id, email, phone] of [
        ["p-cap-2", "p2@example.invalid", "+971501112234"],
        ["p-cap-3", "p3@example.invalid", "+971501112235"],
        ["p-cap-4", "p4@example.invalid", "+971501112236"],
      ]) {
        prismaMock.parent.findUnique.mockResolvedValue(makeParent(id, email, phone));
        const r = await app.inject({
          method: "POST",
          url: "/v1/auth/login",
          payload: { email, password: "CorrectHorseBatteryStaple1!" },
        });
        expect(r.statusCode).toBe(401);
        expect(r.json().error).toBe("mfa_sms_required");
      }

      // 6th global send -> 429 sms_global_limit_reached.
      prismaMock.parent.findUnique.mockResolvedValue(makeParent("p-cap-5", "p5@example.invalid", "+971501112237"));
      const globalBlocked = await app.inject({
        method: "POST",
        url: "/v1/auth/login",
        payload: { email: "p5@example.invalid", password: "CorrectHorseBatteryStaple1!" },
      });
      expect(globalBlocked.statusCode).toBe(429);
      expect(globalBlocked.json().error).toBe("sms_global_limit_reached");

      const warns = warnSpy.mock.calls.flat().join(" ");
      expect(warns).toContain("[security:sms-spike]");
      expect(warns).not.toContain("501112233");
    } finally {
      warnSpy.mockRestore();
      await app.close();
    }
  });

  /**
   * Mutant: return 200 or mint session when SMS sender is disabled/failed, or omit recoveryOptions on login.
   */
  it("distinguishes disabled / temporarily_failed / permanently_failed and preserves recovery path when SMS is down", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const parentRow = {
      id: "parent-down",
      familyId: "fam-1",
      email: "down@example.invalid",
      passwordHash,
      displayName: "Parent",
      role: "owner",
      mfaEnabled: true,
      mfaSecret: null,
      phoneNumber: "+971501112233",
      phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
      mfaSmsEnabled: true,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockResolvedValue(parentRow);

    // 1. Default DisabledSmsSender -> login returns 401 mfa_sms_unavailable with recoveryOptions (zero session).
    setSmsSender(new DisabledSmsSender());
    const disabledLogin = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "down@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(disabledLogin.statusCode).toBe(401);
    expect(disabledLogin.json()).toEqual({
      error: "mfa_sms_unavailable",
      deliveryStatus: "disabled",
      channel: "sms",
      recoveryOptions: ["recovery_code", "mfa_reset"],
    });

    // 2. Transient provider failure on /phone/start returns 503 and releases cooldown so retry succeeds.
    prismaMock.parent.findUnique.mockResolvedValue({ ...parentRow, phoneVerifiedAt: null, phoneNumber: null });
    setSmsSender(new CaptureSmsSender(() => ({ status: "temporarily_failed", reason: "sns_503" })));
    const tempFail = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app, "fam-1", "parent-down"),
      payload: { phoneNumber: "+971501112233" },
    });
    expect(tempFail.statusCode).toBe(503);
    expect(tempFail.json().deliveryStatus).toBe("temporarily_failed");

    // Immediate retry succeeds once provider recovers (cooldown was released).
    setSmsSender(new CaptureSmsSender());
    const retryOk = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app, "fam-1", "parent-down"),
      payload: { phoneNumber: "+971501112233" },
    });
    expect(retryOk.statusCode).toBe(200);

    // 3. Permanent failure returns 422.
    fakeRedisStore.delete("sms:2fa:cooldown:parent-down:link_phone");
    setSmsSender(new CaptureSmsSender(() => ({ status: "permanently_failed", reason: "opted_out" })));
    const permFail = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app, "fam-1", "parent-down"),
      payload: { phoneNumber: "+971501112233" },
    });
    expect(permFail.statusCode).toBe(422);
    expect(permFail.json().deliveryStatus).toBe("permanently_failed");

    await app.close();
  });

  /**
   * Mutant: leave `mfaSmsEnabled: true` during `/mfa/recover` -> recovered parent could still login via SMS without re-enrolment.
   */
  it("disables mfaSmsEnabled during /mfa/recover while retaining verified phone for deliberate re-enrolment", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    setEmailSender(new CaptureEmailSender());
    const plainCode = generateRecoveryCodeBatch(1)[0];
    const rawCode = formatRecoveryCode(plainCode);
    const parentRow = {
      id: "parent-rec",
      familyId: "fam-1",
      email: "rec@example.invalid",
      passwordHash,
      displayName: "Parent",
      role: "owner",
      mfaEnabled: true,
      mfaSecret: generateTotpSecret(),
      phoneNumber: "+971501112233",
      phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
      mfaSmsEnabled: true,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockResolvedValue(parentRow);
    prismaMock.parentMfaRecoveryCode.findFirst.mockResolvedValue({
      id: "rc-1",
      parentId: "parent-rec",
      codeHash: hashRecoveryCode(plainCode),
      usedAt: null,
    });
    prismaMock.parentMfaRecoveryCode.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.parentMfaRecoveryCode.deleteMany.mockResolvedValue({ count: 9 });
    prismaMock.parentPushToken.deleteMany.mockResolvedValue({ count: 0 });
    prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      if ((data.sessionVersion as { increment?: number } | undefined)?.increment) {
        parentRow.sessionVersion += (data.sessionVersion as { increment: number }).increment;
      }
      if ("mfaSecret" in data) parentRow.mfaSecret = data.mfaSecret as string | null;
      if ("mfaSmsEnabled" in data) parentRow.mfaSmsEnabled = data.mfaSmsEnabled as boolean;
      return parentRow;
    });

    const recoverRes = await app.inject({
      method: "POST",
      url: "/v1/auth/mfa/recover",
      payload: { email: "rec@example.invalid", password: "CorrectHorseBatteryStaple1!", code: rawCode },
    });
    expect(recoverRes.statusCode).toBe(200);
    expect(recoverRes.json().recoveryToken).toBeTruthy();
    expect(parentRow.mfaSecret).toBeNull();
    expect(parentRow.mfaSmsEnabled).toBe(false);
    // Verified phone stays intact for deliberate re-enrolment behind re-auth.
    expect(parentRow.phoneNumber).toBe("+971501112233");
    expect(parentRow.phoneVerifiedAt).toBeInstanceOf(Date);

    await app.close();
  });

  /**
   * Mutant: clear fallback maps when full during Redis outage -> existing parents lose cooldown/daily
   * cap enforcement and new keys bypass the fail-closed saturation bound.
   */
  it("fails closed under Redis outage when in-process fallback maps saturate at 1,000 keys without clearing existing state", async () => {
    const redisDown = async () => {
      throw new Error("ECONNREFUSED redis");
    };
    fakeRedis.get.mockImplementation(redisDown);
    fakeRedis.set.mockImplementation(redisDown);
    fakeRedis.incr.mockImplementation(redisDown);
    fakeRedis.del.mockImplementation(redisDown);

    try {
      const env: NodeJS.ProcessEnv = {
        SMS_2FA_PARENT_DAILY_CAP: "1",
        SMS_2FA_GLOBAL_DAILY_CAP: "2000",
        SMS_2FA_SPIKE_THRESHOLD: "2000",
      };

      // Saturate fallbackCooldowns (1,000 entries) and fallbackCounters (~1,000 entries).
      for (let i = 0; i < PHONE_MFA_FALLBACK_MAX_ENTRIES; i++) {
        const res = await claimSmsSendQuotas(`sat-parent-${i}`, "login", env);
        if (i < PHONE_MFA_FALLBACK_MAX_ENTRIES - 2) {
          // global-day + spike bucket also live in fallbackCounters, so first 998 parents pass both maps.
          expect(res.ok).toBe(true);
        }
      }

      // 1. Existing parent-0 MUST still be blocked by its active cooldown (map was NOT cleared).
      const existingAgain = await claimSmsSendQuotas("sat-parent-0", "login", env);
      expect(existingAgain).toEqual({ ok: false, reason: "sms_cooldown_active" });

      // 2. Even after releasing parent-0's cooldown, parent-0 STILL hits its retained daily cap (=1).
      await releaseSmsCooldown("sat-parent-0", "login");
      const existingDailyCap = await claimSmsSendQuotas("sat-parent-0", "login", env);
      expect(existingDailyCap).toEqual({ ok: false, reason: "sms_daily_limit_reached" });

      // 3. A brand-new key past capacity MUST fail closed (never clears existing keys).
      const overflowNew = await claimSmsSendQuotas("sat-parent-overflow", "login", env);
      expect(overflowNew.ok).toBe(false);
    } finally {
      // Restore fakeRedis default implementations for subsequent tests.
      fakeRedis.get.mockImplementation(async (key: string) => fakeRedisStore.get(key) ?? null);
      fakeRedis.set.mockImplementation(async (key: string, value: string, ...args: unknown[]) => {
        const hasNx = args.includes("NX");
        if (hasNx && fakeRedisStore.has(key)) return null;
        fakeRedisStore.set(key, value);
        return "OK";
      });
      fakeRedis.incr.mockImplementation(async (key: string) => {
        const next = Number(fakeRedisStore.get(key) ?? "0") + 1;
        fakeRedisStore.set(key, String(next));
        return next;
      });
      fakeRedis.del.mockImplementation(async (key: string) => (fakeRedisStore.delete(key) ? 1 : 0));
    }
  });

  /**
   * Mutant: read `challenge.attempts` before incrementing instead of atomically claiming an attempt
   * slot via conditional `updateMany` -> N parallel wrong guesses execute >5 digest comparisons.
   */
  it("caps parallel wrong codes at 5 comparisons atomically via claim-first updateMany (Ahmed #1323 Finding 2)", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const sms = new CaptureSmsSender();
    setSmsSender(sms);

    const parentRow = {
      id: "parent-race",
      familyId: "fam-1",
      email: "race@example.invalid",
      passwordHash,
      displayName: "Parent",
      role: "owner",
      mfaEnabled: true,
      mfaSecret: null,
      phoneNumber: "+971501112233",
      phoneVerifiedAt: new Date("2026-11-28T00:00:00Z"),
      mfaSmsEnabled: true,
      sessionVersion: 0,
    };
    prismaMock.parent.findUnique.mockResolvedValue(parentRow);

    const loginRes = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: "race@example.invalid", password: "CorrectHorseBatteryStaple1!" },
    });
    expect(loginRes.statusCode).toBe(401);
    const challengeId = loginRes.json().challengeId as string;
    const realCode = extractSixDigitCode(sms.sent[0].body);
    const wrongCode = realCode === "000000" ? "999999" : "000000";

    // Make findUnique yield once before updateMany so all 12 concurrent requests observe attempts=0
    // on their initial read, simulating the exact parallel race Ahmed flagged.
    const baseFindUnique = prismaMock.phoneVerificationChallenge.findUnique.getMockImplementation()!;
    prismaMock.phoneVerificationChallenge.findUnique.mockImplementation(async (args: { where: { id: string } }) => {
      const row = await baseFindUnique(args);
      await new Promise((r) => setImmediate(r));
      return row ? { ...row } : null;
    });

    const verifySpy = vi.spyOn(phoneMfaLib, "verifyPhoneChallengeDigest");
    try {
      const responses = await Promise.all(
        Array.from({ length: 12 }, () =>
          app.inject({
            method: "POST",
            url: "/v1/auth/login/sms-verify",
            payload: { challengeId, code: wrongCode },
          }),
        ),
      );

      // Every single parallel request must be rejected (401 or 429) — never 200.
      for (const r of responses) {
        expect([401, 429]).toContain(r.statusCode);
      }
      // At most 5 digest comparisons are permitted across all 12 parallel requests.
      expect(verifySpy).toHaveBeenCalledTimes(5);
      // Persisted attempt count is capped at 5 and challenge is locked.
      const finalRow = challenges.get(challengeId)!;
      expect(finalRow.attempts).toBe(5);
      expect(finalRow.lockedAt).toBeInstanceOf(Date);
      // Even submitting the REAL code afterward is refused with 429 challenge_locked.
      const afterLock = await app.inject({
        method: "POST",
        url: "/v1/auth/login/sms-verify",
        payload: { challengeId, code: realCode },
      });
      expect(afterLock.statusCode).toBe(429);
      expect(afterLock.json().error).toBe("challenge_locked");
    } finally {
      verifySpy.mockRestore();
      await app.close();
    }
  });
});
