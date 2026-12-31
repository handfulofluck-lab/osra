/**
 * Shared outbound SMS provider seam (#1305 Items 10 & 13, Codex contract 7247891026,
 * AWS End User Messaging SMS v2 adapter + staging email mirror per Claude 7303133926 / 7303745741).
 *
 * - `SmsSender.send({ to, body }): Promise<SmsResult>` where `to` is validated E.164 and `body`
 *   is already-rendered text.
 * - `SmsResult.status` is closed: `accepted | temporarily_failed | permanently_failed | disabled`.
 *   `accepted` means the provider accepted the message for delivery; it does not assert handset receipt.
 * - Callers own retry and idempotency policies (SOS and expiring 2FA codes have different lifetimes).
 * - Zero AWS SDK types, phone numbers, codes, email addresses, or message bodies in errors or logs.
 */

import {
  PinpointSMSVoiceV2Client,
  SendTextMessageCommand,
  type SendTextMessageCommandInput,
} from "@aws-sdk/client-pinpoint-sms-voice-v2";
import { getEmailSender, type EmailSender } from "../email/index.js";
import { SpendLimitedSmsSender } from "./spend.js";

export interface SmsMessage {
  /** Validated E.164 destination phone number (e.g. "+971501234567"). */
  to: string;
  /** Already-rendered transactional text body; never logged by senders. */
  body: string;
  /** Only `"sos"` may use the last part of the monthly limit (`spend.ts`). */
  purpose?: "sos";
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
export const STAGING_SMS_MIRROR_SUBJECT = "OSRA staging: your SMS code";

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
 * `AWS_SMS_REGION` takes precedence so staging can pin SMS to a specific region independently of
 * the API task region; falls back to `AWS_REGION` / `AWS_DEFAULT_REGION`.
 */
export function resolveAwsSmsRegion(env: NodeJS.ProcessEnv = process.env): string | null {
  const candidate = env.AWS_SMS_REGION?.trim() || env.AWS_REGION?.trim() || "";
  return candidate.length > 0 ? candidate : null;
}

/** Same staging deployment scope guard used by `lib/stagingQaModel.ts`. */
export function isStagingSmsMirrorScope(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.OSRA_DEPLOYMENT_SCOPE === "staging";
}

let warnedMirrorOutsideStaging = false;

/** Reset one-shot production-guard warning state (tests only). */
export function resetStagingSmsMirrorWarningForTest(): void {
  warnedMirrorOutsideStaging = false;
}

/**
 * Parses `OSRA_STAGING_SMS_EMAIL_MIRROR` (`{ "+1...": "email" }`) only under staging deployment
 * scope (`OSRA_DEPLOYMENT_SCOPE === "staging"`). Outside staging, ignores the variable completely
 * and emits at most one warning with zero addresses, phone numbers, or raw JSON.
 */
export function parseStagingSmsEmailMirror(
  env: NodeJS.ProcessEnv = process.env,
): ReadonlyMap<string, string> {
  const raw = env.OSRA_STAGING_SMS_EMAIL_MIRROR?.trim() ?? "";
  if (!raw) return new Map();
  if (!isStagingSmsMirrorScope(env)) {
    if (!warnedMirrorOutsideStaging) {
      warnedMirrorOutsideStaging = true;
      console.warn("[sms] OSRA_STAGING_SMS_EMAIL_MIRROR ignored outside staging deployment scope");
    }
    return new Map();
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    console.warn("[sms] OSRA_STAGING_SMS_EMAIL_MIRROR is not valid JSON; mirror disabled");
    return new Map();
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    console.warn("[sms] OSRA_STAGING_SMS_EMAIL_MIRROR must be a JSON object; mirror disabled");
    return new Map();
  }
  const map = new Map<string, string>();
  for (const [phoneRaw, emailRaw] of Object.entries(parsed as Record<string, unknown>)) {
    const phone = normalizeE164Phone(phoneRaw);
    const email = typeof emailRaw === "string" ? emailRaw.trim() : "";
    if (phone && email.length > 3 && email.includes("@")) {
      map.set(phone, email);
    }
  }
  return map;
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function buildStagingMirrorEmail(body: string): { subject: string; text: string; html: string } {
  const safeHtmlBody = escapeHtml(body).replace(/\r?\n/g, "<br>");
  const text = [
    "OSRA staging copy of your SMS message:",
    "",
    body,
    "",
    "نسخة من رسالة تطبيق أسرة النصية (بيئة الاختبار فقط):",
    body,
  ].join("\n");
  const html = [
    "<p>OSRA staging copy of your SMS message:</p>",
    `<p><strong>${safeHtmlBody}</strong></p>`,
    '<p dir="rtl" lang="ar">نسخة من رسالة تطبيق أسرة النصية (بيئة الاختبار فقط):</p>',
    `<p dir="rtl" lang="ar"><strong>${safeHtmlBody}</strong></p>`,
  ].join("");
  return { subject: STAGING_SMS_MIRROR_SUBJECT, text, html };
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
 * Staging-only wrapper (#1305 B3, Claude 7303745741 / 7316632181): sends the SMS via `inner` as
 * normal and, ONLY when `result.status === "accepted"`, `OSRA_DEPLOYMENT_SCOPE === "staging"`, and
 * the normalized destination is in `OSRA_STAGING_SMS_EMAIL_MIRROR`, also emails the exact same text
 * to the mapped address via the configured email sender. On any SMS failure, sends NO mirror email
 * and returns the exact same failure result as production so testers never receive an invalidated code.
 *
 * Outside staging scope, never sends any mirror email and logs at most one warning (zero PII).
 */
export class StagingEmailMirrorSmsSender implements SmsSender {
  get name(): string {
    return this.inner.name;
  }

  constructor(
    private readonly inner: SmsSender,
    private readonly env: NodeJS.ProcessEnv = process.env,
    private readonly emailSenderProvider: () => EmailSender = () => getEmailSender(this.env),
  ) {}

  async send(message: SmsMessage): Promise<SmsResult> {
    let result: SmsResult;
    try {
      result = await this.inner.send(message);
    } catch {
      result = { status: "temporarily_failed", reason: "aws_transient_error" };
    }

    // Claude 7316632181: diagnostic mirror only fires when AWS accepted the SMS.
    if (result.status !== "accepted") return result;

    const mirrorMap = parseStagingSmsEmailMirror(this.env);
    if (mirrorMap.size === 0) return result;

    const destination = normalizeE164Phone(message.to);
    if (!destination) return result;
    const mirrorEmail = mirrorMap.get(destination);
    if (!mirrorEmail) return result;
    if (typeof message.body !== "string" || message.body.trim().length === 0) return result;

    const { subject, text, html } = buildStagingMirrorEmail(message.body);
    try {
      const emailRes = await this.emailSenderProvider().send({
        to: mirrorEmail,
        subject,
        text,
        html,
      });
      if (emailRes.ok && emailRes.delivered !== false) {
        console.info("[sms] staging email mirror outcome=sent");
      } else if (emailRes.ok) {
        console.warn("[sms] staging email mirror outcome=unconfigured");
      } else {
        console.warn("[sms] staging email mirror outcome=failed");
      }
    } catch {
      console.warn("[sms] staging email mirror outcome=failed");
    }
    return result;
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
  const originationIdentity = env.SMS_ORIGINATION_IDENTITY?.trim() || undefined;
  return new AwsSmsSender(
    (input) => client.send(new SendTextMessageCommand(input as unknown as SendTextMessageCommandInput)),
    {
      originationIdentity,
      configurationSetName: env.AWS_SMS_CONFIGURATION_SET,
      maxPrice: env.AWS_SMS_MAX_PRICE,
    },
  );
}

function resolveSenderFromEnv(env: NodeJS.ProcessEnv): SmsSender {
  const provider = (env.SMS_PROVIDER ?? "").trim().toLowerCase();
  let base: SmsSender;
  if (provider === "aws") {
    const region = resolveAwsSmsRegion(env);
    if (!region) {
      console.warn("[sms] SMS_PROVIDER=aws but AWS_SMS_REGION/AWS_REGION missing; SMS disabled");
      base = new DisabledSmsSender();
    } else {
      base = new SpendLimitedSmsSender(buildAwsSmsSender(region, env));
    }
  } else {
    base = new DisabledSmsSender();
  }
  // Parse once at resolution time so a misconfigured production env warns immediately without leaking PII,
  // and wrap when the mirror env var is present in staging scope.
  if (env.OSRA_STAGING_SMS_EMAIL_MIRROR?.trim()) {
    const mirror = parseStagingSmsEmailMirror(env);
    if (mirror.size > 0) {
      return new StagingEmailMirrorSmsSender(base, env);
    }
  }
  return base;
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
