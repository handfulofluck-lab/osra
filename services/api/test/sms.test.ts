import { afterEach, describe, expect, it, vi } from "vitest";
import {
  AwsSmsSender,
  DisabledSmsSender,
  getSmsSender,
  resolveAwsSmsRegion,
  setSmsSender,
  smsEnabled,
  type SmsSender,
} from "../src/lib/sms/index.js";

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
    vi.restoreAllMocks();
  });

  it("selects AwsSmsSender for SMS_PROVIDER=aws with region, fails closed without region, and respects setSmsSender", () => {
    expect(resolveAwsSmsRegion({ AWS_SMS_REGION: "eu-central-1", AWS_REGION: "me-central-1" })).toBe("eu-central-1");
    expect(resolveAwsSmsRegion({ AWS_REGION: "eu-central-1" })).toBe("eu-central-1");
    expect(resolveAwsSmsRegion({ AWS_DEFAULT_REGION: "eu-west-1" })).toBe("eu-west-1");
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
});
