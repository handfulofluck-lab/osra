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
import type { EmailMessage, EmailSender } from "../src/lib/email/index.js";
import {
  AwsWhatsAppOtpSender,
  DisabledWhatsAppOtpSender,
  STAGING_WHATSAPP_MIRROR_SUBJECT,
  StagingEmailMirrorOtpSender,
  StagingMockWhatsAppOtpSender,
  buildWhatsAppAuthTemplatePayload,
  getOtpSender,
  otpEnabled,
  resetWhatsAppMockWarningForTest,
  resolveAwsWhatsAppRegion,
  resolveOtpChannel,
  setOtpSender,
  type OtpMessage,
  type OtpResult,
  type OtpSender,
} from "../src/lib/otp/index.js";
import {
  claimSmsSendQuotas,
  releaseSmsCooldown,
  resetPhoneMfaFallbackState,
} from "../src/lib/phoneMfa.js";
import { resetStagingSmsMirrorWarningForTest, setSmsSender } from "../src/lib/sms/index.js";

/**
 * #1645: WhatsApp OTP provider (AWS End User Messaging Social + staging mock) and per-number rate limits.
 *
 * Mutants covered:
 * - M-W1: ignoring `OTP_CHANNEL=whatsapp` or allowing `WHATSAPP_PROVIDER=aws` without region/originationId/valid template
 *         breaks factory selection & fail-closed tests.
 * - M-W2: omitting the Copy Code button component or sending `+` prefix in Meta `to` breaks the auth template payload test.
 * - M-W3: allowing arbitrary free text or non-6-digit codes into `sendOtp` breaks the template-abuse lock test.
 * - M-W4: leaking raw AWS error messages, phone numbers, or OTP codes into results or logs breaks the canary zero-leak test.
 * - M-W5: enabling `WHATSAPP_PROVIDER=mock` outside `OSRA_DEPLOYMENT_SCOPE=staging`, or accepting unallowlisted numbers,
 *         breaks the staging-only mock guard tests.
 * - M-W6: skipping per-target-phone HMAC rate limits or putting raw phone numbers in Redis keys breaks the per-number cap
 *         and cross-account cooldown tests.
 * - M-W7: applying cross-account per-number buckets to `login` breaks the login-isolation test (`osra-security#137`).
 * - M-W8: claiming `otp:phone-owner` or incrementing `otp:phone-day` when a caller/global check refuses breaks the
 *         claim-ordering isolation tests.
 * - M-W9: omitting `otp:phone-day` refund on transient delivery failures (or refunding permanent failures) breaks the
 *         F2 transient-failure refund test.
 * - M-W10: failing to memoize `getOtpSender()` on `process.env` breaks the sender caching test.
 */
describe("WhatsApp OTP provider & OTP_CHANNEL switch (#1645)", () => {
  afterEach(() => {
    setOtpSender(null);
    setSmsSender(null);
    resetWhatsAppMockWarningForTest();
    resetStagingSmsMirrorWarningForTest();
    resetPhoneMfaFallbackState();
    fakeRedisStore.clear();
    fakeRedisSets.clear();
    vi.restoreAllMocks();
  });

  it("switches channels via OTP_CHANNEL and fails closed when AWS WhatsApp config is incomplete or invalid", () => {
    expect(resolveOtpChannel({})).toBe("sms");
    expect(resolveOtpChannel({ OTP_CHANNEL: "sms" })).toBe("sms");
    expect(resolveOtpChannel({ OTP_CHANNEL: "whatsapp" })).toBe("whatsapp");
    expect(resolveOtpChannel({ OTP_CHANNEL: "WHATSAPP" })).toBe("whatsapp");

    expect(
      resolveAwsWhatsAppRegion({
        AWS_WHATSAPP_REGION: "me-central-1",
        AWS_SMS_REGION: "eu-central-1",
        AWS_REGION: "eu-north-1",
      }),
    ).toBe("me-central-1");
    expect(resolveAwsWhatsAppRegion({ AWS_SMS_REGION: "eu-central-1" })).toBe("eu-central-1");
    expect(resolveAwsWhatsAppRegion({ AWS_REGION: "eu-central-1" })).toBe("eu-central-1");
    expect(resolveAwsWhatsAppRegion({})).toBeNull();

    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);

    // Valid AWS WhatsApp config in eu-central-1.
    const awsValid = getOtpSender({
      OTP_CHANNEL: "whatsapp",
      WHATSAPP_PROVIDER: "aws",
      AWS_WHATSAPP_REGION: "eu-central-1",
      WHATSAPP_ORIGINATION_PHONE_NUMBER_ID: "phone-number-id-0123456789abcdef",
    });
    expect(awsValid.channel).toBe("whatsapp");
    expect(awsValid.name).toBe("whatsapp-aws");
    expect(
      otpEnabled({
        OTP_CHANNEL: "whatsapp",
        WHATSAPP_PROVIDER: "aws",
        AWS_WHATSAPP_REGION: "eu-central-1",
        WHATSAPP_ORIGINATION_PHONE_NUMBER_ID: "phone-number-id-0123456789abcdef",
      }),
    ).toBe(true);

    // Fail-closed: missing region.
    expect(
      getOtpSender({
        OTP_CHANNEL: "whatsapp",
        WHATSAPP_PROVIDER: "aws",
        WHATSAPP_ORIGINATION_PHONE_NUMBER_ID: "phone-number-id-0123456789abcdef",
      }).name,
    ).toBe("disabled");

    // Fail-closed: missing origination phone number ID.
    expect(
      getOtpSender({
        OTP_CHANNEL: "whatsapp",
        WHATSAPP_PROVIDER: "aws",
        AWS_WHATSAPP_REGION: "eu-central-1",
      }).name,
    ).toBe("disabled");

    // Fail-closed: unsafe template name or language (template-abuse guard).
    expect(
      getOtpSender({
        OTP_CHANNEL: "whatsapp",
        WHATSAPP_PROVIDER: "aws",
        AWS_WHATSAPP_REGION: "eu-central-1",
        WHATSAPP_ORIGINATION_PHONE_NUMBER_ID: "phone-number-id-0123456789abcdef",
        WHATSAPP_TEMPLATE_NAME: "Bad Template!",
      }).name,
    ).toBe("disabled");
    expect(
      getOtpSender({
        OTP_CHANNEL: "whatsapp",
        WHATSAPP_PROVIDER: "aws",
        AWS_WHATSAPP_REGION: "eu-central-1",
        WHATSAPP_ORIGINATION_PHONE_NUMBER_ID: "phone-number-id-0123456789abcdef",
        WHATSAPP_TEMPLATE_LANG: "en-US;drop",
      }).name,
    ).toBe("disabled");

    // Fail-closed: mock outside staging.
    expect(
      getOtpSender({
        OTP_CHANNEL: "whatsapp",
        WHATSAPP_PROVIDER: "mock",
        OSRA_DEPLOYMENT_SCOPE: "production",
      }).name,
    ).toBe("disabled");
    expect(warn).toHaveBeenCalled();

    // Allowed: mock inside staging.
    const stagingMock = getOtpSender({
      OTP_CHANNEL: "whatsapp",
      WHATSAPP_PROVIDER: "mock",
      OSRA_DEPLOYMENT_SCOPE: "staging",
    });
    expect(stagingMock.channel).toBe("whatsapp");
    expect(stagingMock.name).toBe("whatsapp-mock");
  });

  it("builds strict Meta AUTHENTICATION template payload (body + copy-code button) and sends via AWS Social Messaging", async () => {
    const calls: Array<{
      originationPhoneNumberId?: string;
      metaApiVersion?: string;
      decodedPayload: Record<string, unknown>;
    }> = [];
    const sender = new AwsWhatsAppOtpSender(
      async (input) => {
        const raw = new TextDecoder().decode(input.message);
        calls.push({
          originationPhoneNumberId: input.originationPhoneNumberId,
          metaApiVersion: input.metaApiVersion,
          decodedPayload: JSON.parse(raw) as Record<string, unknown>,
        });
        return { messageId: "wamid.12345" };
      },
      {
        originationPhoneNumberId: "phone-number-id-abc123",
        templateName: "osra_auth_otp",
        templateLanguage: "en",
        metaApiVersion: "v20.0",
      },
    );

    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const res = await sender.sendOtp({
      to: "+971 50-123-4567",
      code: "482917",
      purpose: "link_phone",
    });

    expect(res).toEqual({ status: "accepted", messageId: "wamid.12345" });
    expect(calls).toHaveLength(1);
    expect(calls[0].originationPhoneNumberId).toBe("phone-number-id-abc123");
    expect(calls[0].metaApiVersion).toBe("v20.0");
    expect(calls[0].decodedPayload).toEqual(
      buildWhatsAppAuthTemplatePayload({
        to: "+971501234567",
        code: "482917",
        templateName: "osra_auth_otp",
        templateLanguage: "en",
      }),
    );
    expect(calls[0].decodedPayload).toEqual({
      messaging_product: "whatsapp",
      recipient_type: "individual",
      to: "971501234567",
      type: "template",
      template: {
        name: "osra_auth_otp",
        language: { code: "en" },
        components: [
          { type: "body", parameters: [{ type: "text", text: "482917" }] },
          { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: "482917" }] },
        ],
      },
    });
    const logged = info.mock.calls.flat().join(" ");
    expect(logged).not.toContain("482917");
    expect(logged).not.toContain("971501234567");
  });

  it("blocks template abuse by rejecting non-6-digit codes and non-E.164 numbers before calling AWS", async () => {
    const transport = vi.fn(async () => ({ messageId: "never" }));
    const sender = new AwsWhatsAppOtpSender(transport, {
      originationPhoneNumberId: "phone-number-id-abc123",
    });

    expect(await sender.sendOtp({ to: "0501234567", code: "123456", purpose: "link_phone" })).toEqual({
      status: "permanently_failed",
      reason: "invalid_destination",
    });
    for (const badCode of ["", "12345", "1234567", "12345a", "Visit https://evil.test"]) {
      expect(await sender.sendOtp({ to: "+971501234567", code: badCode, purpose: "link_phone" })).toEqual({
        status: "permanently_failed",
        reason: "invalid_code_format",
      });
    }
    expect(transport).not.toHaveBeenCalled();
  });

  it("maps AWS Social Messaging errors to closed OtpResult statuses with zero PII or raw error leaks", async () => {
    const cases: Array<{
      err: unknown;
      expectedStatus: "temporarily_failed" | "permanently_failed";
      expectedReason: string;
    }> = [
      {
        err: Object.assign(new Error("Throttled +971501234567 code 482917 CANARY_WA_RAW"), {
          name: "ThrottledRequestException",
          $metadata: { httpStatusCode: 429 },
        }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_throttled",
      },
      {
        err: Object.assign(new Error("Limit exceeded CANARY_WA_RAW"), {
          name: "LimitExceededException",
          $metadata: { httpStatusCode: 429 },
        }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_throttled",
      },
      {
        err: Object.assign(new Error("Internal service error CANARY_WA_RAW"), {
          name: "InternalServiceException",
          $metadata: { httpStatusCode: 500 },
        }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_server_error",
      },
      {
        err: Object.assign(new Error("ETIMEDOUT 1.2.3.4"), { name: "TimeoutError" }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_network_error",
      },
      {
        err: Object.assign(new Error("Invalid parameter for +971501234567"), {
          name: "InvalidParametersException",
          $metadata: { httpStatusCode: 400 },
        }),
        expectedStatus: "permanently_failed",
        expectedReason: "aws_validation_error",
      },
      {
        err: Object.assign(new Error("AccessDeniedByMetaException for +971501234567"), {
          name: "AccessDeniedByMetaException",
          $metadata: { httpStatusCode: 403 },
        }),
        expectedStatus: "permanently_failed",
        expectedReason: "aws_access_denied",
      },
      {
        err: Object.assign(new Error("Phone ID not found"), {
          name: "ResourceNotFoundException",
          $metadata: { httpStatusCode: 404 },
        }),
        expectedStatus: "permanently_failed",
        expectedReason: "aws_resource_not_found",
      },
    ];

    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);

    for (const c of cases) {
      const sender = new AwsWhatsAppOtpSender(
        async () => {
          throw c.err;
        },
        { originationPhoneNumberId: "phone-number-id-abc123" },
      );
      const res = await sender.sendOtp({ to: "+971501234567", code: "482917", purpose: "login" });
      expect(res).toEqual({ status: c.expectedStatus, reason: c.expectedReason });
    }

    const allLogs = [...log.mock.calls, ...info.mock.calls, ...warn.mock.calls, ...error.mock.calls]
      .flat()
      .map(String)
      .join("\n");
    for (const canary of ["+971501234567", "971501234567", "482917", "CANARY_WA_RAW"]) {
      expect(allLogs).not.toContain(canary);
    }

    const disabled = new DisabledWhatsAppOtpSender();
    expect(await disabled.sendOtp({ to: "+971501234567", code: "482917", purpose: "login" })).toEqual({
      status: "disabled",
      reason: "whatsapp_disabled",
    });
  });

  it("enforces staging-only guard and allowlist on StagingMockWhatsAppOtpSender and StagingEmailMirrorOtpSender", async () => {
    const emails: EmailMessage[] = [];
    const fakeEmail: EmailSender = {
      name: "ses",
      async send(msg) {
        emails.push(msg);
        return { ok: true, id: "em-1" };
      },
    };

    // Outside staging: refused completely, zero emails sent.
    const prodMock = new StagingMockWhatsAppOtpSender(
      {
        OSRA_DEPLOYMENT_SCOPE: "production",
        OSRA_STAGING_WHATSAPP_MOCK_NUMBERS: "+971501234567",
      },
      () => fakeEmail,
    );
    expect(await prodMock.sendOtp({ to: "+971501234567", code: "654321", purpose: "link_phone" })).toEqual({
      status: "disabled",
      reason: "whatsapp_mock_outside_staging",
    });
    expect(emails).toHaveLength(0);

    // Inside staging: unallowlisted number rejected, allowlisted number accepted + mirrored if mapped.
    const stagingEnv: NodeJS.ProcessEnv = {
      OSRA_DEPLOYMENT_SCOPE: "staging",
      OSRA_STAGING_WHATSAPP_MOCK_NUMBERS: "+971501111111",
      OSRA_STAGING_SMS_EMAIL_MIRROR: JSON.stringify({ "+971502222222": "tester@example.test" }),
    };
    const stagingMock = new StagingMockWhatsAppOtpSender(stagingEnv, () => fakeEmail);
    expect(await stagingMock.sendOtp({ to: "+971509999999", code: "654321", purpose: "link_phone" })).toEqual({
      status: "permanently_failed",
      reason: "whatsapp_mock_number_not_allowed",
    });

    const plainAllow = await stagingMock.sendOtp({ to: "+971501111111", code: "112233", purpose: "link_phone" });
    expect(plainAllow.status).toBe("accepted");
    expect(emails).toHaveLength(0);

    const mirroredAllow = await stagingMock.sendOtp({ to: "+971502222222", code: "445566", purpose: "login" });
    expect(mirroredAllow.status).toBe("accepted");
    expect(emails).toHaveLength(1);
    expect(emails[0].to).toBe("tester@example.test");
    expect(emails[0].subject).toBe(STAGING_WHATSAPP_MIRROR_SUBJECT);
    expect(emails[0].text).toContain("445566");

    // StagingEmailMirrorOtpSender mirrors ONLY when inner accepts.
    const failingInner: OtpSender = {
      name: "whatsapp-aws",
      channel: "whatsapp",
      async sendOtp() {
        return { status: "temporarily_failed", reason: "aws_throttled" };
      },
    };
    const mirrorWrapper = new StagingEmailMirrorOtpSender(failingInner, stagingEnv, () => fakeEmail);
    expect(await mirrorWrapper.sendOtp({ to: "+971502222222", code: "778899", purpose: "login" })).toEqual({
      status: "temporarily_failed",
      reason: "aws_throttled",
    });
    expect(emails).toHaveLength(1);
  });

  it("enforces HMAC-keyed per-target-phone daily cap and cross-account 60s cooldown without raw phone numbers in Redis keys", async () => {
    const env: NodeJS.ProcessEnv = {
      SMS_CODE_HMAC_SECRET: "test-hmac-secret-1645",
      SMS_2FA_PARENT_DAILY_CAP: "10",
      OTP_PHONE_DAILY_CAP: "2",
      SMS_2FA_GLOBAL_DAILY_CAP: "100",
    };
    const target = "+971507778899";

    // Parent A sends to target -> OK.
    expect((await claimSmsSendQuotas("parent-A", "link_phone", env, target)).ok).toBe(true);

    // Parent B trying the SAME target within 60s -> blocked with generic retry reason (no cross-account cooldown oracle).
    expect(await claimSmsSendQuotas("parent-B", "link_phone", env, target)).toEqual({
      ok: false,
      reason: "sms_temporarily_unavailable",
    });

    // Release Parent A's cooldown (without refunding daily cap) -> Parent B can now claim 2nd slot for target.
    await releaseSmsCooldown("parent-A", "link_phone", target, env);
    expect((await claimSmsSendQuotas("parent-B", "link_phone", env, target)).ok).toBe(true);

    // Release Parent B's cooldown -> Parent C tries 3rd send to the same number -> blocked by OTP_PHONE_DAILY_CAP=2!
    await releaseSmsCooldown("parent-B", "link_phone", target, env);
    expect(await claimSmsSendQuotas("parent-C", "link_phone", env, target)).toEqual({
      ok: false,
      reason: "sms_daily_limit_reached",
    });

    // Zero raw phone numbers in any Redis key!
    for (const key of fakeRedisStore.keys()) {
      expect(key).not.toContain("971507778899");
      expect(key).not.toContain("507778899");
    }
  });

  it("isolates login from cross-account per-number buckets and never locks/increments phone buckets on caller/global refusals", async () => {
    // Mutant M-W7: remove `purpose !== "login"` from `claimSmsSendQuotas` -> parent-B login fails with 429.
    // Mutant M-W8: claim `otp:phone-owner` or increment `otp:phone-day` before caller/global checks -> blocked caller locks target.
    const env: NodeJS.ProcessEnv = {
      SMS_CODE_HMAC_SECRET: "test-hmac-secret-1645",
      SMS_2FA_PARENT_DAILY_CAP: "10",
      OTP_PHONE_DAILY_CAP: "2",
      SMS_2FA_GLOBAL_DAILY_CAP: "100",
    };
    const victimPhone = "+971501112233";

    // Account A exhausts the per-number daily cap AND holds the 60s owner lock via `link_phone`.
    expect((await claimSmsSendQuotas("parent-A", "link_phone", env, victimPhone)).ok).toBe(true);
    await releaseSmsCooldown("parent-A", "link_phone", victimPhone, env);
    expect((await claimSmsSendQuotas("parent-A", "link_phone", env, victimPhone)).ok).toBe(true);
    // Confirm cross-account link_phone is now capped for third parties.
    expect(await claimSmsSendQuotas("parent-C", "link_phone", env, victimPhone)).toEqual({
      ok: false,
      reason: "sms_daily_limit_reached",
    });

    // Victim parent-B's `login` challenge STILL succeeds even when `targetPhone` is passed.
    expect((await claimSmsSendQuotas("parent-B", "login", env, victimPhone)).ok).toBe(true);

    // Caller refused by own cooldown does NOT lock a different target phone or spend its daily cap.
    const freshPhone = "+971504445566";
    expect(await claimSmsSendQuotas("parent-A", "link_phone", env, freshPhone)).toEqual({
      ok: false,
      reason: "sms_cooldown_active",
    });
    // Another parent can immediately claim `freshPhone` with full cap intact.
    expect((await claimSmsSendQuotas("parent-D", "link_phone", env, freshPhone)).ok).toBe(true);

    // Global cap exhaustion does NOT increment `otp:phone-day` or lock `otp:phone-owner`.
    const cappedEnv: NodeJS.ProcessEnv = {
      ...env,
      SMS_2FA_GLOBAL_DAILY_CAP: "1",
    };
    const globalTarget = "+971506667788";
    expect(await claimSmsSendQuotas("parent-E", "link_phone", cappedEnv, globalTarget)).toEqual({
      ok: false,
      reason: "sms_global_limit_reached",
    });
    const keysBefore = [...fakeRedisStore.keys()];
    expect(keysBefore.filter((k) => k.startsWith("otp:phone-owner:"))).toHaveLength(2);
    // Once global cap allows, parent-E still gets the full per-number cap (2 sends) on globalTarget.
    expect((await claimSmsSendQuotas("parent-E", "link_phone", env, globalTarget)).ok).toBe(true);
    await releaseSmsCooldown("parent-E", "link_phone", globalTarget, env);
    expect((await claimSmsSendQuotas("parent-F", "link_phone", env, globalTarget)).ok).toBe(true);
  });

  it("refunds otp:phone-day only on transient failure and memoizes getOtpSender() on process.env", async () => {
    // Mutant M-W9: omit refundPhoneDailyCap decrement -> 3rd transient attempt fails with sms_daily_limit_reached.
    // Mutant M-W10: build a new sender on every getOtpSender() call -> `s1 === s2` fails.
    const env: NodeJS.ProcessEnv = {
      SMS_CODE_HMAC_SECRET: "test-hmac-secret-1645",
      SMS_2FA_PARENT_DAILY_CAP: "10",
      OTP_PHONE_DAILY_CAP: "2",
      SMS_2FA_GLOBAL_DAILY_CAP: "100",
    };
    const target = "+971508889900";
    for (let i = 0; i < 4; i += 1) {
      const claim = await claimSmsSendQuotas("parent-T", "link_phone", env, target);
      expect(claim.ok).toBe(true);
      await releaseSmsCooldown("parent-T", "link_phone", target, env, { refundPhoneDailyCap: true });
    }
    // Permanent failures do NOT refund otp:phone-day -> cap of 2 still holds.
    expect((await claimSmsSendQuotas("parent-T1", "link_phone", env, target)).ok).toBe(true);
    await releaseSmsCooldown("parent-T1", "link_phone", target, env);
    expect((await claimSmsSendQuotas("parent-T2", "link_phone", env, target)).ok).toBe(true);
    await releaseSmsCooldown("parent-T2", "link_phone", target, env);
    expect(await claimSmsSendQuotas("parent-T3", "link_phone", env, target)).toEqual({
      ok: false,
      reason: "sms_daily_limit_reached",
    });

    // Memoization on process.env
    const prevChannel = process.env.OTP_CHANNEL;
    const prevProvider = process.env.WHATSAPP_PROVIDER;
    const prevRegion = process.env.AWS_WHATSAPP_REGION;
    const prevOrig = process.env.WHATSAPP_ORIGINATION_PHONE_NUMBER_ID;
    try {
      process.env.OTP_CHANNEL = "whatsapp";
      process.env.WHATSAPP_PROVIDER = "aws";
      process.env.AWS_WHATSAPP_REGION = "eu-central-1";
      process.env.WHATSAPP_ORIGINATION_PHONE_NUMBER_ID = "phone-number-id-cache-test";
      resetWhatsAppMockWarningForTest();
      const s1 = getOtpSender();
      const s2 = getOtpSender();
      expect(s1).toBe(s2);
      expect(otpEnabled()).toBe(true);
      expect(getOtpSender()).toBe(s1);
    } finally {
      if (prevChannel === undefined) delete process.env.OTP_CHANNEL;
      else process.env.OTP_CHANNEL = prevChannel;
      if (prevProvider === undefined) delete process.env.WHATSAPP_PROVIDER;
      else process.env.WHATSAPP_PROVIDER = prevProvider;
      if (prevRegion === undefined) delete process.env.AWS_WHATSAPP_REGION;
      else process.env.AWS_WHATSAPP_REGION = prevRegion;
      if (prevOrig === undefined) delete process.env.WHATSAPP_ORIGINATION_PHONE_NUMBER_ID;
      else process.env.WHATSAPP_ORIGINATION_PHONE_NUMBER_ID = prevOrig;
      resetWhatsAppMockWarningForTest();
    }
  });
});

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

class CaptureOtpSender implements OtpSender {
  readonly name = "capture-whatsapp";
  readonly channel = "whatsapp" as const;
  sent: OtpMessage[] = [];
  constructor(private readonly respond: (msg: OtpMessage) => OtpResult = () => ({ status: "accepted", messageId: "wamid-1" })) {}
  async sendOtp(message: OtpMessage): Promise<OtpResult> {
    this.sent.push(message);
    return this.respond(message);
  }
}

describe("Auth routes with WhatsApp OTP channel (#1645)", () => {
  let passwordHash: string;
  let challenges: Map<string, StoredChallenge>;

  beforeEach(async () => {
    resetPrismaMock();
    resetPhoneMfaFallbackState();
    fakeRedisStore.clear();
    fakeRedisSets.clear();
    passwordHash = await argon2.hash("CorrectHorseBatteryStaple1!");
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
  });

  afterEach(() => {
    setOtpSender(null);
    setSmsSender(null);
  });

  it("verifies phone and completes 2FA login over WhatsApp channel, returning channel metadata and resendAfterSeconds", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const wa = new CaptureOtpSender();
    setOtpSender(wa);

    const parentRow = {
      id: "parent-wa-1",
      familyId: "fam-wa-1",
      email: "wa-parent@example.test",
      passwordHash,
      displayName: "WA Parent",
      role: "owner",
      mfaEnabled: false,
      mfaSecret: null,
      mfaSmsEnabled: false,
      phoneNumber: null as string | null,
      phoneVerifiedAt: null as Date | null,
      sessionVersion: 1,
    };
    prismaMock.parent.findUnique.mockImplementation(async () => ({ ...parentRow }));
    prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      if ("phoneNumber" in data) parentRow.phoneNumber = data.phoneNumber as string;
      if ("phoneVerifiedAt" in data) parentRow.phoneVerifiedAt = data.phoneVerifiedAt as Date;
      return { ...parentRow };
    });
    prismaMock.child.findMany.mockResolvedValue([]);
    prismaMock.mfaResetRequest.findMany.mockResolvedValue([]);
    prismaMock.mfaResetRequest.updateMany.mockResolvedValue({ count: 0 });

    // 1. /mfa/status reports otpChannel: "whatsapp"
    const statusRes = await app.inject({
      method: "GET",
      url: "/v1/auth/mfa/status",
      headers: authHeader(app, "fam-wa-1", "parent-wa-1"),
    });
    expect(statusRes.statusCode).toBe(200);
    expect(statusRes.json().otpChannel).toBe("whatsapp");

    // 2. /phone/start sends 6-digit OTP via WhatsApp sender and reports channel + resendAfterSeconds
    const startRes = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: authHeader(app, "fam-wa-1", "parent-wa-1"),
      payload: { phoneNumber: "+971501234567" },
    });
    expect(startRes.statusCode).toBe(200);
    const startBody = startRes.json();
    expect(startBody.channel).toBe("whatsapp");
    expect(startBody.resendAfterSeconds).toBe(60);
    expect(startBody.maskedPhone).toBe("***67");
    expect(wa.sent).toHaveLength(1);
    expect(wa.sent[0]).toMatchObject({ to: "+971501234567", purpose: "link_phone" });
    expect(wa.sent[0].code).toMatch(/^\d{6}$/);

    // 3. /phone/confirm verifies the WhatsApp OTP
    const confirmRes = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/confirm",
      headers: authHeader(app, "fam-wa-1", "parent-wa-1"),
      payload: { challengeId: startBody.challengeId, code: wa.sent[0].code },
    });
    expect(confirmRes.statusCode).toBe(200);
    expect(confirmRes.json().phoneVerified).toBe(true);

    // 4. Login with phone 2FA enabled sends WhatsApp login OTP with channel: "whatsapp"
    parentRow.mfaEnabled = true;
    parentRow.mfaSmsEnabled = true;
    const loginRes = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: parentRow.email, password: "CorrectHorseBatteryStaple1!" },
    });
    expect(loginRes.statusCode).toBe(401);
    const loginBody = loginRes.json();
    expect(loginBody.error).toBe("mfa_sms_required");
    expect(loginBody.channel).toBe("whatsapp");
    expect(wa.sent).toHaveLength(2);
    expect(wa.sent[1].purpose).toBe("login");

    // 5. /login/sms-verify completes login with the WhatsApp OTP
    const verifyRes = await app.inject({
      method: "POST",
      url: "/v1/auth/login/sms-verify",
      payload: { challengeId: loginBody.challengeId, code: wa.sent[1].code },
    });
    expect(verifyRes.statusCode).toBe(200);
    expect(verifyRes.json().token).toBeTruthy();

    await app.close();
  });

  it("allows verified parent B to log in after parent A exhausts link_phone cap on B's number, and refunds transient failures on /phone/start", async () => {
    const prevPhoneCap = process.env.OTP_PHONE_DAILY_CAP;
    const prevParentCap = process.env.SMS_2FA_PARENT_DAILY_CAP;
    process.env.OTP_PHONE_DAILY_CAP = "2";
    process.env.SMS_2FA_PARENT_DAILY_CAP = "10";
    try {
      const app = await buildApp(authRoutes, "/v1/auth");
      let mode: "accepted" | "temporarily_failed" | "permanently_failed" = "temporarily_failed";
      const wa = new CaptureOtpSender(() =>
        mode === "accepted"
          ? { status: "accepted", messageId: "wamid-ok" }
          : { status: mode, reason: mode === "temporarily_failed" ? "aws_throttled" : "aws_validation_error" },
      );
      setOtpSender(wa);

      const parentA = {
        id: "parent-A-137",
        familyId: "fam-A-137",
        email: "parent-a@example.test",
        passwordHash,
        displayName: "Parent A",
        role: "owner",
        mfaEnabled: false,
        mfaSecret: null,
        mfaSmsEnabled: false,
        phoneNumber: null as string | null,
        phoneVerifiedAt: null as Date | null,
        sessionVersion: 1,
      };
      const parentB = {
        id: "parent-B-137",
        familyId: "fam-B-137",
        email: "parent-b@example.test",
        passwordHash,
        displayName: "Parent B",
        role: "owner",
        mfaEnabled: true,
        mfaSecret: null,
        mfaSmsEnabled: true,
        phoneNumber: "+971509876543",
        phoneVerifiedAt: new Date("2026-12-01T00:00:00Z"),
        sessionVersion: 1,
      };
      prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string; email?: string } }) => {
        if (where.id === parentA.id || where.email === parentA.email) return { ...parentA };
        if (where.id === parentB.id || where.email === parentB.email) return { ...parentB };
        return null;
      });
      prismaMock.child.findMany.mockResolvedValue([]);
      prismaMock.mfaResetRequest.findMany.mockResolvedValue([]);
      prismaMock.mfaResetRequest.updateMany.mockResolvedValue({ count: 0 });

      // F2 route check: 4 consecutive transient failures refund otp:phone-day (cap=2) so none hits 429 daily limit.
      for (let i = 0; i < 4; i += 1) {
        const res = await app.inject({
          method: "POST",
          url: "/v1/auth/phone/start",
          headers: authHeader(app, parentA.familyId, parentA.id),
          payload: { phoneNumber: parentB.phoneNumber },
        });
        expect(res.statusCode).toBe(503);
        expect(res.json().error).toBe("sms_temporarily_unavailable");
      }

      // Now Parent A sends 2 accepted link_phone requests to Parent B's verified number (exhausting OTP_PHONE_DAILY_CAP=2).
      mode = "accepted";
      const s1 = await app.inject({
        method: "POST",
        url: "/v1/auth/phone/start",
        headers: authHeader(app, parentA.familyId, parentA.id),
        payload: { phoneNumber: parentB.phoneNumber },
      });
      expect(s1.statusCode).toBe(200);
      await releaseSmsCooldown(parentA.id, "link_phone", parentB.phoneNumber);
      const s2 = await app.inject({
        method: "POST",
        url: "/v1/auth/phone/start",
        headers: authHeader(app, parentA.familyId, parentA.id),
        payload: { phoneNumber: parentB.phoneNumber },
      });
      expect(s2.statusCode).toBe(200);

      // Parent B's login challenge MUST still go out (401 mfa_sms_required, NOT 429).
      const loginB = await app.inject({
        method: "POST",
        url: "/v1/auth/login",
        payload: { email: parentB.email, password: "CorrectHorseBatteryStaple1!" },
      });
      expect(loginB.statusCode).toBe(401);
      expect(loginB.json().error).toBe("mfa_sms_required");
      expect(loginB.json().channel).toBe("whatsapp");

      await app.close();
    } finally {
      if (prevPhoneCap === undefined) delete process.env.OTP_PHONE_DAILY_CAP;
      else process.env.OTP_PHONE_DAILY_CAP = prevPhoneCap;
      if (prevParentCap === undefined) delete process.env.SMS_2FA_PARENT_DAILY_CAP;
      else process.env.SMS_2FA_PARENT_DAILY_CAP = prevParentCap;
    }
  });
});
