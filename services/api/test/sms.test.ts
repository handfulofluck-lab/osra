import { afterEach, describe, expect, it, vi } from "vitest";
import {
  AwsSmsSender,
  DisabledSmsSender,
  STAGING_SMS_MIRROR_SUBJECT,
  StagingEmailMirrorSmsSender,
  getSmsSender,
  parseStagingSmsEmailMirror,
  resetStagingSmsMirrorWarningForTest,
  resolveAwsSmsRegion,
  setSmsSender,
  smsEnabled,
  type SmsSender,
} from "../src/lib/sms/index.js";
import type { EmailMessage, EmailSender } from "../src/lib/email/index.js";

/**
 * #1305 Batch B3 (Claude 7303133926 / Codex contract 7247891026):
 * AWS End User Messaging SMS v2 (`SendTextMessage`) adapter behind `setSmsSender` / `getSmsSender`.
 *
 * Mutants covered:
 * - M-S1: ignoring `SMS_PROVIDER=aws` or constructing an AWS sender when region is missing breaks
 *         factory selection & fail-closed tests.
 * - M-S2: omitting `MessageType: "TRANSACTIONAL"` or dropping optional `OriginationIdentity` /
 *         `ConfigurationSetName` / `MaxPrice` breaks the SendTextMessage payload test.
 * - M-S3: leaking raw AWS error message, phone number, OTP code, or body into `SmsResult.reason` or
 *         console logs breaks the canary zero-leak test.
 * - M-S4: misclassifying throttling / 5xx / network errors as permanent, or validation / access-denied
 *         errors as temporary, breaks the closed `SmsResult` mapping tests.
 * - M-S5: forwarding non-E.164 numbers or empty bodies to AWS breaks the pre-send validation test.
 */
describe("AWS End User Messaging SMS v2 sender (#1305 B3)", () => {
  afterEach(() => {
    setSmsSender(null);
    resetStagingSmsMirrorWarningForTest();
    vi.restoreAllMocks();
  });

  it("selects AwsSmsSender for SMS_PROVIDER=aws with region, fails closed without region, and respects setSmsSender", () => {
    expect(resolveAwsSmsRegion({ AWS_SMS_REGION: "eu-central-1", AWS_REGION: "me-central-1" })).toBe("eu-central-1");
    expect(resolveAwsSmsRegion({ AWS_REGION: "eu-central-1" })).toBe("eu-central-1");
    expect(resolveAwsSmsRegion({})).toBeNull();

    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);

    const awsSender = getSmsSender({ SMS_PROVIDER: "aws", AWS_REGION: "eu-central-1" });
    expect(awsSender.name).toBe("aws");
    expect(smsEnabled({ SMS_PROVIDER: "aws", AWS_REGION: "eu-central-1" })).toBe(true);

    // Fail-closed: SMS_PROVIDER=aws without any region must not guess a region.
    const noRegion = getSmsSender({ SMS_PROVIDER: "aws" });
    expect(noRegion.name).toBe("disabled");
    expect(smsEnabled({ SMS_PROVIDER: "aws" })).toBe(false);
    expect(warn).toHaveBeenCalled();

    // Unset / disabled stays DisabledSmsSender.
    expect(getSmsSender({}).name).toBe("disabled");
    expect(getSmsSender({ SMS_PROVIDER: "disabled", AWS_REGION: "eu-central-1" }).name).toBe("disabled");
    expect(smsEnabled({ SMS_PROVIDER: "disabled", AWS_REGION: "eu-central-1" })).toBe(false);

    // Explicit setSmsSender override always wins.
    const injected: SmsSender = { name: "custom-test", async send() { return { status: "accepted", messageId: "m-1" }; } };
    setSmsSender(injected);
    expect(getSmsSender({ SMS_PROVIDER: "aws", AWS_REGION: "eu-central-1" })).toBe(injected);
    expect(smsEnabled({})).toBe(true);
  });

  it("sends TRANSACTIONAL SendTextMessage input with normalized E.164 and optional AWS config fields", async () => {
    const calls: Array<Record<string, unknown>> = [];
    const sender = new AwsSmsSender(
      async (input) => {
        calls.push(input);
        return { MessageId: "aws-msg-12345" };
      },
      {
        originationIdentity: "OSRA",
        configurationSetName: "osra-staging-sms",
        maxPrice: "0.50",
      },
    );

    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const res = await sender.send({ to: "+20 10-9988-7766", body: "OSRA verification code: 482917" });
    expect(res).toEqual({ status: "accepted", messageId: "aws-msg-12345" });
    expect(calls).toEqual([
      {
        DestinationPhoneNumber: "+201099887766",
        MessageBody: "OSRA verification code: 482917",
        MessageType: "TRANSACTIONAL",
        OriginationIdentity: "OSRA",
        ConfigurationSetName: "osra-staging-sms",
        MaxPrice: "0.50",
      },
    ]);
    // Optional fields omitted cleanly when not configured.
    const minimalCalls: Array<Record<string, unknown>> = [];
    const minimal = new AwsSmsSender(async (input) => {
      minimalCalls.push(input);
      return { MessageId: "aws-msg-min" };
    });
    expect(await minimal.send({ to: "+97450123456", body: "SOS alert from Lina" })).toEqual({
      status: "accepted",
      messageId: "aws-msg-min",
    });
    expect(minimalCalls).toEqual([
      {
        DestinationPhoneNumber: "+97450123456",
        MessageBody: "SOS alert from Lina",
        MessageType: "TRANSACTIONAL",
      },
    ]);
    expect(info.mock.calls.flat().join(" ")).not.toContain("482917");
    expect(info.mock.calls.flat().join(" ")).not.toContain("+201099887766");
  });

  it("rejects invalid E.164 numbers and empty bodies permanently without calling AWS", async () => {
    const transport = vi.fn(async () => ({ MessageId: "never" }));
    const sender = new AwsSmsSender(transport);

    expect(await sender.send({ to: "0501234567", body: "Hello" })).toEqual({
      status: "permanently_failed",
      reason: "invalid_destination",
    });
    expect(await sender.send({ to: "+97450123456", body: "   " })).toEqual({
      status: "permanently_failed",
      reason: "empty_body",
    });
    expect(transport).not.toHaveBeenCalled();
  });

  it("maps AWS End User Messaging errors to closed SmsResult statuses without leaking numbers, codes, bodies, or raw AWS text", async () => {
    const cases: Array<{
      err: unknown;
      expectedStatus: "temporarily_failed" | "permanently_failed";
      expectedReason: string;
    }> = [
      {
        err: Object.assign(new Error("Throttled for +201099887766 code 482917 CANARY_RAW"), {
          name: "ThrottlingException",
          $metadata: { httpStatusCode: 429 },
        }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_throttled",
      },
      {
        err: Object.assign(new Error("Monthly spend limit reached for +97450123456"), {
          name: "ServiceQuotaExceededException",
          $metadata: { httpStatusCode: 402 },
        }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_quota_exceeded",
      },
      {
        err: Object.assign(new Error("Internal error CANARY_RAW"), {
          name: "InternalServerException",
          $metadata: { httpStatusCode: 500 },
        }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_server_error",
      },
      {
        err: Object.assign(new Error("connect ETIMEDOUT 1.2.3.4"), { name: "TimeoutError" }),
        expectedStatus: "temporarily_failed",
        expectedReason: "aws_network_error",
      },
      {
        err: Object.assign(new Error("DestinationPhoneNumber +201099887766 is not verified in sandbox"), {
          name: "ValidationException",
          $metadata: { httpStatusCode: 400 },
        }),
        expectedStatus: "permanently_failed",
        expectedReason: "aws_validation_error",
      },
      {
        err: Object.assign(new Error("User is not authorized to perform sms-voice:SendTextMessage"), {
          name: "AccessDeniedException",
          $metadata: { httpStatusCode: 403 },
        }),
        expectedStatus: "permanently_failed",
        expectedReason: "aws_access_denied",
      },
      {
        err: Object.assign(new Error("OriginationIdentity not found"), {
          name: "ResourceNotFoundException",
          $metadata: { httpStatusCode: 404 },
        }),
        expectedStatus: "permanently_failed",
        expectedReason: "aws_resource_not_found",
      },
      {
        err: Object.assign(new Error("Destination opted out +201099887766"), {
          name: "ConflictException",
          $metadata: { httpStatusCode: 409 },
        }),
        expectedStatus: "permanently_failed",
        expectedReason: "aws_conflict",
      },
    ];

    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);

    for (const c of cases) {
      const sender = new AwsSmsSender(async () => {
        throw c.err;
      });
      const result = await sender.send({
        to: "+201099887766",
        body: "OSRA verification code: 482917 CANARY_BODY",
      });
      expect(result).toEqual({ status: c.expectedStatus, reason: c.expectedReason });
    }

    const allLogs = [...log.mock.calls, ...info.mock.calls, ...warn.mock.calls, ...error.mock.calls]
      .flat()
      .map(String)
      .join("\n");
    for (const canary of ["+201099887766", "1099887766", "+97450123456", "482917", "CANARY_BODY", "CANARY_RAW"]) {
      expect(allLogs).not.toContain(canary);
    }

    // DisabledSmsSender baseline still behaves identically.
    const disabled = new DisabledSmsSender();
    expect(await disabled.send({ to: "+201099887766", body: "482917" })).toEqual({
      status: "disabled",
      reason: "sms_disabled",
    });
  });

  it("mirrors staging SMS to the mapped email address ONLY when AWS accepts, sends no email on SMS failure, skips unmapped numbers, and keeps PII out of logs", async () => {
    const mirrorJson = JSON.stringify({
      "+14254147755": "tester-one@example.test",
      "+14254147970": "tester-two@example.test",
    });
    const stagingEnv: NodeJS.ProcessEnv = {
      OSRA_DEPLOYMENT_SCOPE: "staging",
      OSRA_STAGING_SMS_EMAIL_MIRROR: mirrorJson,
    };

    const emails: EmailMessage[] = [];
    const fakeEmail: EmailSender = {
      name: "ses",
      async send(msg) {
        emails.push(msg);
        return { ok: true, id: "ses-mirror-1" };
      },
    };

    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);

    // 1. Mapped simulator number with accepted SMS -> SMS sent AND bilingual email sent (HTML-escaped).
    const acceptedInner = new AwsSmsSender(async () => ({ MessageId: "sim-ok-1" }), {
      originationIdentity: "phone-4c6310c56c94479594eee67366a16efb",
    });
    const mirrorOnAccepted = new StagingEmailMirrorSmsSender(acceptedInner, stagingEnv, () => fakeEmail);
    const r1 = await mirrorOnAccepted.send({ to: "+14254147755", body: "Your OSRA code is 918273 <script>" });
    expect(r1).toEqual({ status: "accepted", messageId: "sim-ok-1" });
    expect(emails).toHaveLength(1);
    expect(emails[0].to).toBe("tester-one@example.test");
    expect(emails[0].subject).toBe(STAGING_SMS_MIRROR_SUBJECT);
    expect(emails[0].text).toContain("Your OSRA code is 918273 <script>");
    expect(emails[0].text).toContain("نسخة من رسالة تطبيق أسرة النصية (بيئة الاختبار فقط):");
    expect(emails[0].html).toContain("نسخة من رسالة تطبيق أسرة النصية (بيئة الاختبار فقط):");
    expect(emails[0].html).toContain("&lt;script&gt;");
    expect(emails[0].html).toContain('dir="rtl"');

    // 2. Mapped simulator number when SMS FAILS (transient or permanent) -> ZERO mirror email sent,
    // and exact same failure SmsResult returned as production (Claude 7316632181).
    // Mutant: remove `if (result.status !== "accepted") return result;` and `emails` grows to 2+.
    const transientInner = new AwsSmsSender(async () => {
      throw Object.assign(new Error("Simulated failure"), {
        name: "InternalServerException",
        $metadata: { httpStatusCode: 500 },
      });
    });
    const mirrorOnTransient = new StagingEmailMirrorSmsSender(transientInner, stagingEnv, () => fakeEmail);
    const r2 = await mirrorOnTransient.send({ to: "+14254147970", body: "Your OSRA code is 654321" });
    expect(r2).toEqual({ status: "temporarily_failed", reason: "aws_server_error" });
    expect(emails).toHaveLength(1);

    const rejectedInner = new AwsSmsSender(async () => {
      throw Object.assign(new Error("Destination rejected"), {
        name: "ValidationException",
        $metadata: { httpStatusCode: 400 },
      });
    });
    const mirrorOnRejected = new StagingEmailMirrorSmsSender(rejectedInner, stagingEnv, () => fakeEmail);
    const r2b = await mirrorOnRejected.send({ to: "+14254147970", body: "Your OSRA code is 654322" });
    expect(r2b).toEqual({ status: "permanently_failed", reason: "aws_validation_error" });
    expect(emails).toHaveLength(1);

    // 3. Unmapped number -> SMS sent, zero mirror email.
    const r3 = await mirrorOnAccepted.send({ to: "+14254140000", body: "Unmapped code 111222" });
    expect(r3).toEqual({ status: "accepted", messageId: "sim-ok-1" });
    expect(emails).toHaveLength(1);

    // Zero addresses, numbers, or codes in logs.
    const allLogs = [...log.mock.calls, ...info.mock.calls, ...warn.mock.calls, ...error.mock.calls]
      .flat()
      .map(String)
      .join("\n");
    for (const canary of [
      "tester-one@example.test",
      "tester-two@example.test",
      "+14254147755",
      "+14254147970",
      "918273",
      "654321",
    ]) {
      expect(allLogs).not.toContain(canary);
    }
  });

  it("refuses OSRA_STAGING_SMS_EMAIL_MIRROR in production (and outside staging) with one address-free warning", async () => {
    const prodEnv: NodeJS.ProcessEnv = {
      NODE_ENV: "production",
      OSRA_DEPLOYMENT_SCOPE: "production",
      OSRA_STAGING_SMS_EMAIL_MIRROR: JSON.stringify({ "+14254147755": "secret-prod-canary@example.test" }),
    };

    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const emailSpy = vi.fn(async () => ({ ok: true as const, id: "never" }));

    expect(parseStagingSmsEmailMirror(prodEnv).size).toBe(0);
    // Repeated call emits at most ONE warning.
    expect(parseStagingSmsEmailMirror(prodEnv).size).toBe(0);

    const sender = new StagingEmailMirrorSmsSender(
      new AwsSmsSender(async () => ({ MessageId: "prod-ok" })),
      prodEnv,
      () => ({ name: "ses", send: emailSpy }),
    );
    const res = await sender.send({ to: "+14254147755", body: "Production code 555666" });
    expect(res).toEqual({ status: "accepted", messageId: "prod-ok" });
    expect(emailSpy).not.toHaveBeenCalled();

    const warningLines = warn.mock.calls.flat().map(String);
    const scopeWarnings = warningLines.filter((l) => l.includes("OSRA_STAGING_SMS_EMAIL_MIRROR ignored outside staging"));
    expect(scopeWarnings).toHaveLength(1);
    expect(warningLines.join("\n")).not.toContain("secret-prod-canary@example.test");
    expect(warningLines.join("\n")).not.toContain("+14254147755");
  });
});
