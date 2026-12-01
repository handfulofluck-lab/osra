/**
 * Shared outbound SMS provider seam (#1305 Items 10 & 13, Codex contract 7247891026,
 * AWS End User Messaging SMS v2 adapter per Claude 7303133926).
 *
 * - `SmsSender.send({ to, body }): Promise<SmsResult>` where `to` is validated E.164 and `body`
 *   is already-rendered text.
 * - `SmsResult.status` is closed: `accepted | temporarily_failed | permanently_failed | disabled`.
 *   `accepted` means the provider accepted the message for delivery; it does not assert handset receipt.
 * - Callers own retry and idempotency policies (SOS and expiring 2FA codes have different lifetimes).
 * - Zero AWS SDK types, phone numbers, codes, or message bodies in errors or logs.
 */

import {
  PinpointSMSVoiceV2Client,
  SendTextMessageCommand,
  type SendTextMessageCommandInput,
} from "@aws-sdk/client-pinpoint-sms-voice-v2";

export interface SmsMessage {
  /** Validated E.164 destination phone number (e.g. "+971501234567"). */
  to: string;
  /** Already-rendered transactional text body; never logged by senders. */
  body: string;
}

export type SmsResult =
  | { status: "accepted"; messageId?: string }
  | { status: "temporarily_failed"; reason: string }
  | { status: "permanently_failed"; reason: string }
  | { status: "disabled"; reason: string };

export interface SmsSender {
  readonly name: string;
  send(message: SmsMessage): Promise<SmsResult>;
}

const E164_RE = /^\+[1-9]\d{6,14}$/;

/** Normalises and validates a strict E.164 phone number, returning null when invalid. */
export function normalizeE164Phone(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const compact = raw.trim().replace(/[\s\-()]/g, "");
  return E164_RE.test(compact) ? compact : null;
}

/** Masks a phone number to its final 2 digits only so raw numbers never enter logs or diagnostics. */
export function maskPhoneNumber(phone: string): string {
  const digits = phone.replace(/\D/g, "");
  if (digits.length < 4) return "***";
  return `***${digits.slice(-2)}`;
}

/**
 * Resolves the AWS region for End User Messaging SMS v2 from env.
 * `AWS_SMS_REGION` takes precedence so staging can pin SMS to a specific region (e.g. Frankfurt)
 * independently of the API task region; falls back to `AWS_REGION` / `AWS_DEFAULT_REGION`.
 */
export function resolveAwsSmsRegion(env: NodeJS.ProcessEnv = process.env): string | null {
  const candidate =
    env.AWS_SMS_REGION?.trim() || env.AWS_REGION?.trim() || env.AWS_DEFAULT_REGION?.trim() || "";
  return candidate.length > 0 ? candidate : null;
}

export interface AwsSmsSenderOptions {
  originationIdentity?: string;
  configurationSetName?: string;
  maxPrice?: string;
}

type AwsSmsTransport = (input: Record<string, unknown>) => Promise<{ MessageId?: string }>;

/**
 * Maps AWS End User Messaging SMS v2 exceptions to closed `SmsResult` statuses and closed symbolic
 * reason codes. Never echoes `err.message`, numbers, OTP codes, or message bodies.
 */
function classifyAwsSmsError(err: unknown): {
  status: "temporarily_failed" | "permanently_failed";
  reason: string;
} {
  const e = (typeof err === "object" && err !== null ? err : {}) as {
    name?: string;
    code?: string;
    $metadata?: { httpStatusCode?: number };
  };
  const name = typeof e.name === "string" ? e.name : "";
  const code = typeof e.code === "string" ? e.code : "";
  const httpStatus = e.$metadata?.httpStatusCode;

  if (name === "ThrottlingException" || name === "TooManyRequestsException" || httpStatus === 429) {
    return { status: "temporarily_failed", reason: "aws_throttled" };
  }
  if (name === "ServiceQuotaExceededException") {
    return { status: "temporarily_failed", reason: "aws_quota_exceeded" };
  }
  if (name === "InternalServerException" || (typeof httpStatus === "number" && httpStatus >= 500)) {
    return { status: "temporarily_failed", reason: "aws_server_error" };
  }
  if (name === "ValidationException") {
    return { status: "permanently_failed", reason: "aws_validation_error" };
  }
  if (name === "AccessDeniedException" || httpStatus === 401 || httpStatus === 403) {
    return { status: "permanently_failed", reason: "aws_access_denied" };
  }
  if (name === "ResourceNotFoundException" || httpStatus === 404) {
    return { status: "permanently_failed", reason: "aws_resource_not_found" };
  }
  if (name === "ConflictException" || httpStatus === 409) {
    return { status: "permanently_failed", reason: "aws_conflict" };
  }
  if (typeof httpStatus === "number" && httpStatus >= 400 && httpStatus < 500 && httpStatus !== 408) {
    return { status: "permanently_failed", reason: "aws_client_error" };
  }
  if (
    httpStatus === undefined ||
    httpStatus === 408 ||
    name === "TimeoutError" ||
    name === "AbortError" ||
    code === "ECONNRESET" ||
    code === "ETIMEDOUT" ||
    code === "ENOTFOUND"
  ) {
    return { status: "temporarily_failed", reason: "aws_network_error" };
  }
  return { status: "temporarily_failed", reason: "aws_transient_error" };
}

/**
 * AWS End User Messaging SMS v2 (`SendTextMessage`) sender.
 *
 * Credentials come solely from the ECS task role via the default AWS SDK provider chain (never
 * static keys in env). Transport is injected so unit tests assert exact `SendTextMessage` inputs
 * without hitting the network.
 */
export class AwsSmsSender implements SmsSender {
  readonly name = "aws";
  private readonly originationIdentity?: string;
  private readonly configurationSetName?: string;
  private readonly maxPrice?: string;

  constructor(private readonly transport: AwsSmsTransport, options: AwsSmsSenderOptions = {}) {
    const orig = options.originationIdentity?.trim();
    const cfgSet = options.configurationSetName?.trim();
    const maxPrice = options.maxPrice?.trim();
    if (orig) this.originationIdentity = orig;
    if (cfgSet) this.configurationSetName = cfgSet;
    if (maxPrice) this.maxPrice = maxPrice;
  }

  async send(message: SmsMessage): Promise<SmsResult> {
    const destination = normalizeE164Phone(message.to);
    if (!destination) {
      console.warn("[sms] aws send status=permanently_failed reason=invalid_destination");
      return { status: "permanently_failed", reason: "invalid_destination" };
    }
    if (typeof message.body !== "string" || message.body.trim().length === 0) {
      console.warn("[sms] aws send status=permanently_failed reason=empty_body");
      return { status: "permanently_failed", reason: "empty_body" };
    }

    const input: Record<string, unknown> = {
      DestinationPhoneNumber: destination,
      MessageBody: message.body,
      MessageType: "TRANSACTIONAL",
    };
    if (this.originationIdentity) input.OriginationIdentity = this.originationIdentity;
    if (this.configurationSetName) input.ConfigurationSetName = this.configurationSetName;
    if (this.maxPrice) input.MaxPrice = this.maxPrice;

    try {
      const out = await this.transport(input);
      console.info("[sms] aws send status=accepted");
      return out.MessageId ? { status: "accepted", messageId: out.MessageId } : { status: "accepted" };
    } catch (err) {
      const mapped = classifyAwsSmsError(err);
      console.warn(`[sms] aws send status=${mapped.status} reason=${mapped.reason}`);
      return mapped;
    }
  }
}

/**
 * Default disabled sender when `SMS_PROVIDER` is unset, `disabled`, or missing required region.
 * Never writes phone numbers, codes, or message text to logs.
 */
export class DisabledSmsSender implements SmsSender {
  readonly name = "disabled";
  private warned = false;

  async send(_message: SmsMessage): Promise<SmsResult> {
    if (!this.warned) {
      this.warned = true;
      console.warn("[sms] provider disabled; SMS delivery skipped");
    }
    return { status: "disabled", reason: "sms_disabled" };
  }
}

function buildAwsSmsSender(region: string, env: NodeJS.ProcessEnv): SmsSender {
  const client = new PinpointSMSVoiceV2Client({ region });
  return new AwsSmsSender(
    (input) => client.send(new SendTextMessageCommand(input as unknown as SendTextMessageCommandInput)),
    {
      originationIdentity: env.AWS_SMS_ORIGINATION_IDENTITY,
      configurationSetName: env.AWS_SMS_CONFIGURATION_SET,
      maxPrice: env.AWS_SMS_MAX_PRICE,
    },
  );
}

function resolveSenderFromEnv(env: NodeJS.ProcessEnv): SmsSender {
  const provider = (env.SMS_PROVIDER ?? "").trim().toLowerCase();
  if (provider === "aws") {
    const region = resolveAwsSmsRegion(env);
    if (!region) {
      console.warn("[sms] SMS_PROVIDER=aws but AWS_SMS_REGION/AWS_REGION missing; SMS disabled");
      return new DisabledSmsSender();
    }
    return buildAwsSmsSender(region, env);
  }
  return new DisabledSmsSender();
}

let activeSender: SmsSender | null = null;

export function setSmsSender(sender: SmsSender | null): void {
  activeSender = sender;
}

export function getSmsSender(env: NodeJS.ProcessEnv = process.env): SmsSender {
  if (activeSender) return activeSender;
  if (env !== process.env) {
    return resolveSenderFromEnv(env);
  }
  activeSender = resolveSenderFromEnv(env);
  return activeSender;
}

export function smsEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  if (activeSender && activeSender.name !== "disabled") return true;
  const provider = (env.SMS_PROVIDER ?? "").trim().toLowerCase();
  if (provider === "aws") return resolveAwsSmsRegion(env) !== null;
  return provider.length > 0 && provider !== "disabled" && provider !== "unconfigured";
}
