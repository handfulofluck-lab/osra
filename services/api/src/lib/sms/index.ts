/**
 * Shared outbound SMS provider seam (#1305 Items 10 & 13, Codex contract 7247891026).
 *
 * - `SmsSender.send({ to, body }): Promise<SmsResult>` where `to` is validated E.164 and `body`
 *   is already-rendered text.
 * - `SmsResult.status` is closed: `accepted | temporarily_failed | permanently_failed | disabled`.
 *   `accepted` means the provider accepted the message for delivery; it does not assert handset receipt.
 * - Callers own retry and idempotency policies (SOS and expiring 2FA codes have different lifetimes).
 * - Zero AWS SDK types, phone numbers, codes, or message bodies in errors or logs.
 */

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
 * Default disabled sender until Codex wires the approved AWS Frankfurt adapter behind `setSmsSender`.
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

let activeSender: SmsSender | null = null;

export function setSmsSender(sender: SmsSender | null): void {
  activeSender = sender;
}

export function getSmsSender(_env: NodeJS.ProcessEnv = process.env): SmsSender {
  if (activeSender) return activeSender;
  activeSender = new DisabledSmsSender();
  return activeSender;
}

export function smsEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  if (activeSender && activeSender.name !== "disabled") return true;
  const provider = (env.SMS_PROVIDER ?? "").trim().toLowerCase();
  return provider.length > 0 && provider !== "disabled" && provider !== "unconfigured";
}
