/**
 * Shared outbound OTP channel & WhatsApp provider seam (#1645, alongside ADR-0052 SMS in `../sms/index.js`).
 *
 * - `OTP_CHANNEL=whatsapp|sms` selects the delivery channel for parent phone verification and login 2FA
 *   codes. Default when unset is `"sms"` so existing SMS environments and tests stay unchanged; staging
 *   and production set `OTP_CHANNEL=whatsapp` until SMS carrier agreements are in place.
 * - SOS delivery (`sosDelivery.ts`) stays on `getSmsSender()` directly and is unaffected by `OTP_CHANNEL`.
 * - For WhatsApp, prefers **AWS End User Messaging Social** (`@aws-sdk/client-socialmessaging`,
 *   `SendWhatsAppMessageCommand`, supported in both `eu-central-1` and `me-central-1`) so credentials
 *   stay on the ECS task role with no Meta access tokens in Secrets Manager.
 * - Template-abuse lock: `sendOtp()` accepts ONLY a validated 6-digit numeric code (`/^\d{6}$/`) and
 *   injects it into a validated Meta AUTHENTICATION template (body param + Copy Code button param).
 *   Arbitrary free-text cannot be sent through this seam.
 * - Staging-only mock (`WHATSAPP_PROVIDER=mock`) is hard-guarded by `OSRA_DEPLOYMENT_SCOPE === "staging"`
 *   and an explicit E.164 test-number allowlist (`OSRA_STAGING_WHATSAPP_MOCK_NUMBERS` or keys of
 *   `OSRA_STAGING_SMS_EMAIL_MIRROR`), mirroring the code to the staging email mirror when mapped.
 * - Zero AWS SDK types, phone numbers, OTP codes, email addresses, or message payloads in errors or logs.
 */

import {
  SendWhatsAppMessageCommand,
  SocialMessagingClient,
  type SendWhatsAppMessageCommandInput,
} from "@aws-sdk/client-socialmessaging";
import { getEmailSender, type EmailSender } from "../email/index.js";
import { buildPhoneVerificationSmsBody, type PhoneChallengePurpose } from "../phoneMfa.js";
import {
  getSmsSender,
  isStagingSmsMirrorScope,
  normalizeE164Phone,
  parseStagingSmsEmailMirror,
  smsEnabled,
  type SmsResult,
  type SmsSender,
} from "../sms/index.js";

export type OtpChannel = "whatsapp" | "sms";
export type OtpResult = SmsResult;

export interface OtpMessage {
  /** Validated E.164 destination phone number (e.g. "+971501234567"). */
  to: string;
  /** Validated 6-digit numeric OTP code; never logged by senders. */
  code: string;
  /** Challenge purpose for copy/telemetry (`link_phone`, `change_phone`, `login`, `delete_account`, `change_authenticator`). */
  purpose: PhoneChallengePurpose;
  /**
   * The parent's app language when the caller knows it (a BCP-47 tag such as `ar` or `fr-FR`). Only the
   * WhatsApp template sender reads it, to pick the template language (#1691); never logged.
   */
  locale?: string | null;
}

export interface OtpSender {
  readonly name: string;
  readonly channel: OtpChannel;
  sendOtp(message: OtpMessage): Promise<OtpResult>;
}

export const STAGING_WHATSAPP_MIRROR_SUBJECT = "OSRA staging: your WhatsApp code";
export const DEFAULT_WHATSAPP_TEMPLATE_NAME = "osra_verification_code";
export const DEFAULT_WHATSAPP_TEMPLATE_LANG = "en";
// Meta retired Graph API v20.0; v25.0 matches the staging task definition (infra/terraform/env/ecs.tf, #1689).
export const DEFAULT_WHATSAPP_META_API_VERSION = "v25.0";
/**
 * The seven languages the parent app ships, which are also the Meta template language codes of
 * `osra_verification_code` (#1689 item 2). A template language is used for a send only when it is ALSO
 * listed in `WHATSAPP_TEMPLATE_LANGS`, because a send in a language Meta has not approved fails (#1691).
 */
export const WHATSAPP_APP_TEMPLATE_LANGS = ["en", "ar", "fr", "id", "ms", "tr", "ur"] as const;

const SIX_DIGIT_CODE_RE = /^\d{6}$/;
const TEMPLATE_NAME_RE = /^[a-z0-9_]{1,64}$/;
const TEMPLATE_LANG_RE = /^[a-z]{2}(?:_[A-Z]{2})?$/;
const META_API_VERSION_RE = /^v\d+\.\d+$/;

let warnedMockOutsideStaging = false;
const cachedSocialClients = new Map<string, SocialMessagingClient>();
let cachedDefaultWhatsAppSenderKey: string | null = null;
let cachedDefaultWhatsAppSender: OtpSender | null = null;

function getSocialMessagingClient(region: string): SocialMessagingClient {
  let client = cachedSocialClients.get(region);
  if (!client) {
    client = new SocialMessagingClient({ region });
    cachedSocialClients.set(region, client);
  }
  return client;
}

/** Reset one-shot staging-guard warning and memoized sender/client caches (tests only). */
export function resetWhatsAppMockWarningForTest(): void {
  warnedMockOutsideStaging = false;
  cachedDefaultWhatsAppSenderKey = null;
  cachedDefaultWhatsAppSender = null;
  cachedSocialClients.clear();
}

/** Resolves `OTP_CHANNEL` (`whatsapp` | `sms`). Defaults to `sms` when unset or unrecognized. */
export function resolveOtpChannel(env: NodeJS.ProcessEnv = process.env): OtpChannel {
  const raw = (env.OTP_CHANNEL ?? "").trim().toLowerCase();
  return raw === "whatsapp" ? "whatsapp" : "sms";
}

/**
 * Resolves the AWS region for End User Messaging Social (`social-messaging`).
 * Precedence: `AWS_WHATSAPP_REGION` -> `AWS_SMS_REGION` -> `AWS_REGION`.
 */
export function resolveAwsWhatsAppRegion(env: NodeJS.ProcessEnv = process.env): string | null {
  const candidate =
    env.AWS_WHATSAPP_REGION?.trim() || env.AWS_SMS_REGION?.trim() || env.AWS_REGION?.trim() || "";
  return candidate.length > 0 ? candidate : null;
}

/** Validates template name against strict Meta lowercase alphanumeric + underscore pattern. */
export function normalizeWhatsAppTemplateName(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  return TEMPLATE_NAME_RE.test(trimmed) ? trimmed : null;
}

/** Validates Meta template language code (e.g. `en`, `en_US`, `ar`). */
export function normalizeWhatsAppTemplateLang(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  return TEMPLATE_LANG_RE.test(trimmed) ? trimmed : null;
}

/**
 * Parses `WHATSAPP_TEMPLATE_LANGS`: the comma-separated template languages Meta has approved for this
 * number (e.g. `en,ar,fr`). Unset or empty means none, so every send uses the fallback language. Any
 * entry outside {@link WHATSAPP_APP_TEMPLATE_LANGS} returns `null` (the caller fails closed).
 */
export function parseWhatsAppTemplateLangs(raw: unknown): ReadonlySet<string> | null {
  if (raw === undefined || raw === null) return new Set();
  if (typeof raw !== "string") return null;
  const out = new Set<string>();
  for (const part of raw.split(",")) {
    const entry = part.trim();
    if (!entry) continue;
    if (!(WHATSAPP_APP_TEMPLATE_LANGS as readonly string[]).includes(entry)) return null;
    out.add(entry);
  }
  return out;
}

/**
 * The first language of an `Accept-Language` header, or of a bare locale tag, as a lowercase primary
 * subtag (`ar-AE,ar;q=0.9` → `ar`, `fr_FR` → `fr`). `null` when there is nothing usable.
 */
export function primaryLanguageOf(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 256) return null;
  for (const part of raw.split(",")) {
    const tag = part.split(";")[0].trim();
    const m = /^([A-Za-z]{2,3})(?:[-_][A-Za-z0-9]{1,8})*$/.exec(tag);
    if (m) return m[1].toLowerCase();
  }
  return null;
}

/**
 * Template language for one send: the parent's app language when its template is enabled, otherwise
 * the fallback. An unknown, missing or not-yet-approved language never fails the send.
 */
export function resolveWhatsAppTemplateLanguage(
  locale: unknown,
  enabled: ReadonlySet<string>,
  fallback: string,
): string {
  const lang = primaryLanguageOf(locale);
  return lang !== null && enabled.has(lang) ? lang : fallback;
}

/** Validates Meta Graph API version formatted as `v<major>.<minor>` (e.g. `v25.0`). */
export function normalizeWhatsAppMetaApiVersion(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  return META_API_VERSION_RE.test(trimmed) ? trimmed : null;
}

/**
 * Parses allowed staging mock E.164 numbers from `OSRA_STAGING_WHATSAPP_MOCK_NUMBERS` (comma-separated)
 * merged with keys of `OSRA_STAGING_SMS_EMAIL_MIRROR`. Always empty outside `OSRA_DEPLOYMENT_SCOPE=staging`.
 */
export function parseStagingWhatsAppMockAllowlist(
  env: NodeJS.ProcessEnv = process.env,
): ReadonlySet<string> {
  if (!isStagingSmsMirrorScope(env)) return new Set();
  const allowed = new Set<string>();
  const raw = env.OSRA_STAGING_WHATSAPP_MOCK_NUMBERS?.trim() ?? "";
  if (raw) {
    for (const part of raw.split(",")) {
      const normalized = normalizeE164Phone(part);
      if (normalized) allowed.add(normalized);
    }
  }
  const mirrorMap = parseStagingSmsEmailMirror(env);
  for (const phone of mirrorMap.keys()) {
    allowed.add(phone);
  }
  return allowed;
}

/**
 * Builds the strict Meta WhatsApp Cloud API **AUTHENTICATION template** JSON payload for a 6-digit OTP
 * with a Copy Code button. Strips the leading `+` from validated E.164 for Meta's `to` field.
 */
export function buildWhatsAppAuthTemplatePayload(params: {
  to: string;
  code: string;
  templateName: string;
  templateLanguage: string;
}): Record<string, unknown> {
  const digitsTo = params.to.startsWith("+") ? params.to.slice(1) : params.to;
  return {
    messaging_product: "whatsapp",
    recipient_type: "individual",
    to: digitsTo,
    type: "template",
    template: {
      name: params.templateName,
      language: { code: params.templateLanguage },
      components: [
        {
          type: "body",
          parameters: [{ type: "text", text: params.code }],
        },
        {
          type: "button",
          sub_type: "url",
          index: "0",
          parameters: [{ type: "text", text: params.code }],
        },
      ],
    },
  };
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function buildStagingWhatsAppMirrorEmail(code: string, purpose: PhoneChallengePurpose): {
  subject: string;
  text: string;
  html: string;
} {
  const ttlMin = purpose === "login" ? 5 : 10;
  const body =
    purpose === "login"
      ? `OSRA WhatsApp sign-in code: ${code}. Expires in ${ttlMin} minutes. Never share this code.`
      : purpose === "delete_account"
        ? `OSRA WhatsApp code to DELETE your account: ${code}. Expires in ${ttlMin} minutes. Never share this code.`
        : purpose === "change_authenticator"
          ? `OSRA WhatsApp code to CHANGE your authenticator or recovery codes: ${code}. Expires in ${ttlMin} minutes. Never share this code.`
          : `OSRA WhatsApp verification code: ${code}. Expires in ${ttlMin} minutes. Never share this code.`;
  const safeHtmlBody = escapeHtml(body);
  const text = [
    "OSRA staging copy of your WhatsApp verification code:",
    "",
    body,
    "",
    "نسخة من رمز واتساب في تطبيق أسرة (بيئة الاختبار فقط):",
    code,
  ].join("\n");
  const html = [
    "<p>OSRA staging copy of your WhatsApp verification code:</p>",
    `<p><strong>${safeHtmlBody}</strong></p>`,
    '<p dir="rtl" lang="ar">نسخة من رمز واتساب في تطبيق أسرة (بيئة الاختبار فقط):</p>',
    `<p dir="rtl" lang="ar"><strong>${escapeHtml(code)}</strong></p>`,
  ].join("");
  return { subject: STAGING_WHATSAPP_MIRROR_SUBJECT, text, html };
}

/**
 * Maps AWS End User Messaging Social exceptions to closed `OtpResult` statuses and symbolic reason
 * codes. Never echoes `err.message`, numbers, OTP codes, or payload bodies.
 */
function classifyAwsSocialError(err: unknown): {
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

  if (
    name === "ThrottlingException" ||
    name === "TooManyRequestsException" ||
    name === "ThrottledRequestException" ||
    httpStatus === 429
  ) {
    return { status: "temporarily_failed", reason: "aws_throttled" };
  }
  if (name === "LimitExceededException" || name === "ServiceQuotaExceededException") {
    return { status: "temporarily_failed", reason: "aws_quota_exceeded" };
  }
  if (name === "InternalServiceException" || name === "InternalServerException" || (typeof httpStatus === "number" && httpStatus >= 500)) {
    return { status: "temporarily_failed", reason: "aws_server_error" };
  }
  if (name === "ValidationException" || name === "InvalidParametersException") {
    return { status: "permanently_failed", reason: "aws_validation_error" };
  }
  if (name === "AccessDeniedException" || name === "AccessDeniedByMetaException" || httpStatus === 401 || httpStatus === 403) {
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

export interface AwsWhatsAppOtpSenderOptions {
  originationPhoneNumberId: string;
  templateName?: string;
  /** Fallback template language (`WHATSAPP_TEMPLATE_LANG`), used when the parent's language is not enabled. */
  templateLanguage?: string;
  /** Approved per-language templates (`WHATSAPP_TEMPLATE_LANGS`); empty means fallback only. */
  templateLanguages?: Iterable<string>;
  metaApiVersion?: string;
}

type AwsSocialTransport = (
  input: SendWhatsAppMessageCommandInput,
) => Promise<{ messageId?: string }>;

/**
 * AWS End User Messaging Social (`SendWhatsAppMessage`) authentication-template OTP sender.
 *
 * Credentials come solely from the ECS task role via the default AWS SDK provider chain.
 * Transport is injectable so unit tests assert exact `SendWhatsAppMessageCommandInput` payloads
 * without hitting the network.
 */
export class AwsWhatsAppOtpSender implements OtpSender {
  readonly name = "whatsapp-aws";
  readonly channel: OtpChannel = "whatsapp";
  private readonly originationPhoneNumberId: string;
  private readonly templateName: string;
  private readonly templateLanguage: string;
  private readonly templateLanguages: ReadonlySet<string>;
  private readonly metaApiVersion: string;

  constructor(private readonly transport: AwsSocialTransport, options: AwsWhatsAppOtpSenderOptions) {
    this.originationPhoneNumberId = options.originationPhoneNumberId.trim();
    this.templateName =
      normalizeWhatsAppTemplateName(options.templateName) ?? DEFAULT_WHATSAPP_TEMPLATE_NAME;
    this.templateLanguage =
      normalizeWhatsAppTemplateLang(options.templateLanguage) ?? DEFAULT_WHATSAPP_TEMPLATE_LANG;
    this.templateLanguages = new Set(
      [...(options.templateLanguages ?? [])].filter((l) =>
        (WHATSAPP_APP_TEMPLATE_LANGS as readonly string[]).includes(l),
      ),
    );
    this.metaApiVersion =
      normalizeWhatsAppMetaApiVersion(options.metaApiVersion) ?? DEFAULT_WHATSAPP_META_API_VERSION;
  }

  async sendOtp(message: OtpMessage): Promise<OtpResult> {
    const destination = normalizeE164Phone(message.to);
    if (!destination) {
      console.warn("[otp:whatsapp] aws send status=permanently_failed reason=invalid_destination");
      return { status: "permanently_failed", reason: "invalid_destination" };
    }
    if (typeof message.code !== "string" || !SIX_DIGIT_CODE_RE.test(message.code)) {
      console.warn("[otp:whatsapp] aws send status=permanently_failed reason=invalid_code_format");
      return { status: "permanently_failed", reason: "invalid_code_format" };
    }
    if (!this.originationPhoneNumberId) {
      console.warn("[otp:whatsapp] aws send status=disabled reason=missing_origination_id");
      return { status: "disabled", reason: "whatsapp_disabled" };
    }

    const payload = buildWhatsAppAuthTemplatePayload({
      to: destination,
      code: message.code,
      templateName: this.templateName,
      templateLanguage: resolveWhatsAppTemplateLanguage(
        message.locale,
        this.templateLanguages,
        this.templateLanguage,
      ),
    });
    const input: SendWhatsAppMessageCommandInput = {
      originationPhoneNumberId: this.originationPhoneNumberId,
      metaApiVersion: this.metaApiVersion,
      message: new TextEncoder().encode(JSON.stringify(payload)),
    };

    try {
      const out = await this.transport(input);
      console.info("[otp:whatsapp] aws send status=accepted");
      return out.messageId
        ? { status: "accepted", messageId: out.messageId }
        : { status: "accepted" };
    } catch (err) {
      const mapped = classifyAwsSocialError(err);
      console.warn(`[otp:whatsapp] aws send status=${mapped.status} reason=${mapped.reason}`);
      return mapped;
    }
  }
}

/**
 * Staging-only mock WhatsApp OTP sender (#1645: "Until that exists, staging runs with a mocked
 * sender and a test number").
 *
 * Hard-refused outside `OSRA_DEPLOYMENT_SCOPE === "staging"`. Accepts ONLY E.164 numbers explicitly
 * allowlisted in `OSRA_STAGING_WHATSAPP_MOCK_NUMBERS` or `OSRA_STAGING_SMS_EMAIL_MIRROR`; when the
 * number is mapped in `OSRA_STAGING_SMS_EMAIL_MIRROR`, emails the code to the staging test inbox.
 * Never writes phone numbers, codes, or email addresses to logs.
 */
export class StagingMockWhatsAppOtpSender implements OtpSender {
  readonly name = "whatsapp-mock";
  readonly channel: OtpChannel = "whatsapp";

  constructor(
    private readonly env: NodeJS.ProcessEnv = process.env,
    private readonly emailSenderProvider: () => EmailSender = () => getEmailSender(this.env),
  ) {}

  async sendOtp(message: OtpMessage): Promise<OtpResult> {
    if (!isStagingSmsMirrorScope(this.env)) {
      if (!warnedMockOutsideStaging) {
        warnedMockOutsideStaging = true;
        console.warn("[otp:whatsapp] mock sender refused outside staging deployment scope");
      }
      return { status: "disabled", reason: "whatsapp_mock_outside_staging" };
    }
    const destination = normalizeE164Phone(message.to);
    if (!destination) {
      console.warn("[otp:whatsapp] mock send status=permanently_failed reason=invalid_destination");
      return { status: "permanently_failed", reason: "invalid_destination" };
    }
    if (typeof message.code !== "string" || !SIX_DIGIT_CODE_RE.test(message.code)) {
      console.warn("[otp:whatsapp] mock send status=permanently_failed reason=invalid_code_format");
      return { status: "permanently_failed", reason: "invalid_code_format" };
    }

    const allowlist = parseStagingWhatsAppMockAllowlist(this.env);
    if (!allowlist.has(destination)) {
      console.warn("[otp:whatsapp] mock send status=permanently_failed reason=number_not_allowlisted");
      return { status: "permanently_failed", reason: "whatsapp_mock_number_not_allowed" };
    }

    const mirrorMap = parseStagingSmsEmailMirror(this.env);
    const mirrorEmail = mirrorMap.get(destination);
    if (mirrorEmail) {
      const email = buildStagingWhatsAppMirrorEmail(message.code, message.purpose);
      try {
        const res = await this.emailSenderProvider().send({
          to: mirrorEmail,
          subject: email.subject,
          text: email.text,
          html: email.html,
        });
        if (res.ok && res.delivered !== false) {
          console.info("[otp:whatsapp] staging mock email mirror outcome=sent");
        } else if (res.ok) {
          console.warn("[otp:whatsapp] staging mock email mirror outcome=unconfigured");
        } else {
          console.warn("[otp:whatsapp] staging mock email mirror outcome=failed");
        }
      } catch {
        console.warn("[otp:whatsapp] staging mock email mirror outcome=failed");
      }
    }

    console.info("[otp:whatsapp] mock send status=accepted");
    return { status: "accepted", messageId: `wa-mock-${Date.now()}` };
  }
}

/**
 * Staging-only email mirror wrapper for live AWS WhatsApp sends: fires ONLY after `inner.sendOtp`
 * returns `accepted` and ONLY under `OSRA_DEPLOYMENT_SCOPE === "staging"`.
 */
export class StagingEmailMirrorOtpSender implements OtpSender {
  get name(): string {
    return this.inner.name;
  }
  get channel(): OtpChannel {
    return this.inner.channel;
  }

  constructor(
    private readonly inner: OtpSender,
    private readonly env: NodeJS.ProcessEnv = process.env,
    private readonly emailSenderProvider: () => EmailSender = () => getEmailSender(this.env),
  ) {}

  async sendOtp(message: OtpMessage): Promise<OtpResult> {
    let result: OtpResult;
    try {
      result = await this.inner.sendOtp(message);
    } catch {
      result = { status: "temporarily_failed", reason: "aws_transient_error" };
    }
    if (result.status !== "accepted") return result;

    const mirrorMap = parseStagingSmsEmailMirror(this.env);
    if (mirrorMap.size === 0) return result;
    const destination = normalizeE164Phone(message.to);
    if (!destination) return result;
    const mirrorEmail = mirrorMap.get(destination);
    if (!mirrorEmail) return result;

    const email = buildStagingWhatsAppMirrorEmail(message.code, message.purpose);
    try {
      const res = await this.emailSenderProvider().send({
        to: mirrorEmail,
        subject: email.subject,
        text: email.text,
        html: email.html,
      });
      if (res.ok && res.delivered !== false) {
        console.info("[otp:whatsapp] staging email mirror outcome=sent");
      } else if (res.ok) {
        console.warn("[otp:whatsapp] staging email mirror outcome=unconfigured");
      } else {
        console.warn("[otp:whatsapp] staging email mirror outcome=failed");
      }
    } catch {
      console.warn("[otp:whatsapp] staging email mirror outcome=failed");
    }
    return result;
  }
}

/** Disabled WhatsApp sender when `WHATSAPP_PROVIDER` is unset, disabled, or misconfigured. */
export class DisabledWhatsAppOtpSender implements OtpSender {
  readonly name = "disabled";
  readonly channel: OtpChannel = "whatsapp";
  private warned = false;

  async sendOtp(_message: OtpMessage): Promise<OtpResult> {
    if (!this.warned) {
      this.warned = true;
      console.warn("[otp:whatsapp] provider disabled; WhatsApp OTP delivery skipped");
    }
    return { status: "disabled", reason: "whatsapp_disabled" };
  }
}

/** SMS-channel OTP adapter wrapping the shared `SmsSender` seam (`#1644`). */
export class SmsChannelOtpSender implements OtpSender {
  get name(): string {
    return this.smsSender.name;
  }
  readonly channel: OtpChannel = "sms";

  constructor(private readonly smsSender: SmsSender) {}

  async sendOtp(message: OtpMessage): Promise<OtpResult> {
    if (typeof message.code !== "string" || !SIX_DIGIT_CODE_RE.test(message.code)) {
      return { status: "permanently_failed", reason: "invalid_code_format" };
    }
    return this.smsSender.send({
      to: message.to,
      body: buildPhoneVerificationSmsBody(message.code, message.purpose),
    });
  }
}

function buildAwsWhatsAppSender(region: string, env: NodeJS.ProcessEnv): OtpSender {
  const originationPhoneNumberId = env.WHATSAPP_ORIGINATION_PHONE_NUMBER_ID?.trim() ?? "";
  if (!originationPhoneNumberId) {
    console.warn("[otp:whatsapp] WHATSAPP_PROVIDER=aws but WHATSAPP_ORIGINATION_PHONE_NUMBER_ID missing; disabled");
    return new DisabledWhatsAppOtpSender();
  }
  const rawTemplateName = env.WHATSAPP_TEMPLATE_NAME?.trim();
  if (rawTemplateName && !normalizeWhatsAppTemplateName(rawTemplateName)) {
    console.warn("[otp:whatsapp] WHATSAPP_TEMPLATE_NAME invalid; disabled");
    return new DisabledWhatsAppOtpSender();
  }
  const rawTemplateLang = env.WHATSAPP_TEMPLATE_LANG?.trim();
  if (rawTemplateLang && !normalizeWhatsAppTemplateLang(rawTemplateLang)) {
    console.warn("[otp:whatsapp] WHATSAPP_TEMPLATE_LANG invalid; disabled");
    return new DisabledWhatsAppOtpSender();
  }
  const templateLanguages = parseWhatsAppTemplateLangs(env.WHATSAPP_TEMPLATE_LANGS);
  if (!templateLanguages) {
    console.warn("[otp:whatsapp] WHATSAPP_TEMPLATE_LANGS invalid; disabled");
    return new DisabledWhatsAppOtpSender();
  }
  const rawMetaVersion = env.WHATSAPP_META_API_VERSION?.trim();
  if (rawMetaVersion && !normalizeWhatsAppMetaApiVersion(rawMetaVersion)) {
    console.warn("[otp:whatsapp] WHATSAPP_META_API_VERSION invalid; disabled");
    return new DisabledWhatsAppOtpSender();
  }

  const base = new AwsWhatsAppOtpSender(
    // Lazily obtain the region-cached SocialMessagingClient on send so `/mfa/status` checks never allocate an AWS client.
    (input) => getSocialMessagingClient(region).send(new SendWhatsAppMessageCommand(input)),
    {
      originationPhoneNumberId,
      templateName: rawTemplateName || DEFAULT_WHATSAPP_TEMPLATE_NAME,
      templateLanguage: rawTemplateLang || DEFAULT_WHATSAPP_TEMPLATE_LANG,
      templateLanguages,
      metaApiVersion: rawMetaVersion || DEFAULT_WHATSAPP_META_API_VERSION,
    },
  );
  if (env.OSRA_STAGING_SMS_EMAIL_MIRROR?.trim()) {
    const mirror = parseStagingSmsEmailMirror(env);
    if (mirror.size > 0) {
      return new StagingEmailMirrorOtpSender(base, env);
    }
  }
  return base;
}

function whatsAppEnvCacheKey(env: NodeJS.ProcessEnv): string {
  return [
    (env.WHATSAPP_PROVIDER ?? "").trim().toLowerCase(),
    resolveAwsWhatsAppRegion(env) ?? "",
    env.WHATSAPP_ORIGINATION_PHONE_NUMBER_ID?.trim() ?? "",
    env.WHATSAPP_TEMPLATE_NAME?.trim() ?? "",
    env.WHATSAPP_TEMPLATE_LANG?.trim() ?? "",
    env.WHATSAPP_TEMPLATE_LANGS?.trim() ?? "",
    env.WHATSAPP_META_API_VERSION?.trim() ?? "",
    env.OSRA_DEPLOYMENT_SCOPE?.trim() ?? "",
    env.OSRA_STAGING_SMS_EMAIL_MIRROR?.trim() ?? "",
    env.OSRA_STAGING_WHATSAPP_MOCK_NUMBERS?.trim() ?? "",
  ].join("\u0000");
}

function resolveWhatsAppSenderFromEnv(env: NodeJS.ProcessEnv): OtpSender {
  const key = whatsAppEnvCacheKey(env);
  if (env === process.env && cachedDefaultWhatsAppSender && cachedDefaultWhatsAppSenderKey === key) {
    return cachedDefaultWhatsAppSender;
  }
  const sender = buildWhatsAppSenderFromEnvUncached(env);
  if (env === process.env) {
    cachedDefaultWhatsAppSenderKey = key;
    cachedDefaultWhatsAppSender = sender;
  }
  return sender;
}

function buildWhatsAppSenderFromEnvUncached(env: NodeJS.ProcessEnv): OtpSender {
  const provider = (env.WHATSAPP_PROVIDER ?? "").trim().toLowerCase();
  if (provider === "aws") {
    const region = resolveAwsWhatsAppRegion(env);
    if (!region) {
      console.warn("[otp:whatsapp] WHATSAPP_PROVIDER=aws but AWS_WHATSAPP_REGION/AWS_SMS_REGION/AWS_REGION missing; disabled");
      return new DisabledWhatsAppOtpSender();
    }
    return buildAwsWhatsAppSender(region, env);
  }
  if (provider === "mock") {
    if (!isStagingSmsMirrorScope(env)) {
      if (!warnedMockOutsideStaging) {
        warnedMockOutsideStaging = true;
        console.warn("[otp:whatsapp] WHATSAPP_PROVIDER=mock refused outside staging deployment scope");
      }
      return new DisabledWhatsAppOtpSender();
    }
    return new StagingMockWhatsAppOtpSender(env);
  }
  return new DisabledWhatsAppOtpSender();
}

let activeOtpSender: OtpSender | null = null;

export function setOtpSender(sender: OtpSender | null): void {
  activeOtpSender = sender;
}

/**
 * Resolves the active OTP sender:
 * - Explicit `setOtpSender(...)` override always wins (tests).
 * - When `OTP_CHANNEL=whatsapp`, returns the resolved WhatsApp sender (`aws` | `mock` | `disabled`).
 * - When `OTP_CHANNEL=sms` (or unset), wraps `getSmsSender(env)` dynamically so `setSmsSender(...)`
 *   overrides in existing tests continue working transparently.
 */
export function getOtpSender(env: NodeJS.ProcessEnv = process.env): OtpSender {
  if (activeOtpSender) return activeOtpSender;
  if (resolveOtpChannel(env) === "whatsapp") {
    return resolveWhatsAppSenderFromEnv(env);
  }
  return new SmsChannelOtpSender(getSmsSender(env));
}

export function otpEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  if (activeOtpSender) return activeOtpSender.name !== "disabled";
  if (resolveOtpChannel(env) === "whatsapp") {
    const sender = resolveWhatsAppSenderFromEnv(env);
    return sender.name !== "disabled";
  }
  return smsEnabled(env);
}
