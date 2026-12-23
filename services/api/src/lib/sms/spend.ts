import { prisma } from "../../db.js";
import type { SmsMessage, SmsResult, SmsSender } from "./index.js";

/**
 * The monthly SMS limit for all families together (#2027), approved by Karim on 23 Dec 2026: US$100 a month.
 * Everything except an SOS stops at $75, so the last $25 is kept for SOS. Warnings at $25 and $50.
 *
 * These are constants, not settings, because a limit changes only when Karim agrees to a new one.
 *
 * The count is our own estimate, taken before each send from the provider's list price and the number of
 * billed parts. The provider's bill and its account limit remain the authority. Months are UTC.
 *
 * The count is one Postgres row per month, shared by every server, so the limit also holds while Redis is down.
 * Without Postgres nothing is sent, but then no SOS can be stored either.
 */
export const SMS_MONTHLY_LIMIT_USD = 100;
export const SMS_NON_SOS_LIMIT_USD = 75;
export const SMS_WARNING_USD = [25, 50] as const;

/** CloudWatch alarms match on this name (`infra/terraform/env/sms_spend_alarms.tf`). */
export const SMS_SPEND_EVENT = "sms_spend_threshold";
export const SMS_SOS_REFUSED_EVENT = "sms_sos_refused";

const MICRO = 1_000_000;

/** AWS list price in US$ for one part, by calling code, read 23 Dec 2026. North America is the dearest route plus its carrier fee. */
const PRICE_BY_CALLING_CODE: Record<string, number> = {
  "971": 0.10809, // AE
  "966": 0.19501, // SA
  "974": 0.21502, // QA
  "965": 0.28326, // KW
  "973": 0.03549, // BH
  "968": 0.19074, // OM
  "962": 0.34971, // JO
  "353": 0.09556, // IE
  "1": 0.02683, // US, CA
  "20": 0.31384, // EG
  "31": 0.1189, // NL
  "33": 0.07401, // FR
  "34": 0.07, // ES
  "39": 0.08, // IT
  "44": 0.05, // GB
  "46": 0.07256, // SE
  "49": 0.10719, // DE
  "60": 0.25286, // MY
  "61": 0.04, // AU
  "62": 0.42831, // ID
  "90": 0.03, // TR
  "92": 0.45243, // PK
};
/** The dearest country on the list, so a number we have no price for can only be counted too high. */
const UNKNOWN_PRICE = 0.64857;
/** `+1` numbers outside the USA and Canada, which cost far more than the `+1` price above. */
const OTHER_PLUS_ONE =
  /^1(242|246|264|268|284|340|345|441|473|649|658|664|670|671|684|721|758|767|784|787|809|829|849|868|869|876|939)/;

const GSM_BASIC =
  "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà";
const GSM_EXTENDED = "^{}\\[~]|€";

/** Billed parts: 160 characters (153 when split) in the basic SMS alphabet, otherwise 70 (67 when split). */
export function smsPartCount(body: string): number {
  let units = 0;
  for (const ch of body) {
    if (GSM_BASIC.includes(ch)) units += 1;
    else if (GSM_EXTENDED.includes(ch)) units += 2;
    else return body.length <= 70 ? 1 : Math.ceil(body.length / 67);
  }
  return units <= 160 ? 1 : Math.ceil(units / 153);
}

export function estimateSmsCostUsd(e164: string, body: string): number {
  const digits = e164.replace(/^\+/, "");
  const price = OTHER_PLUS_ONE.test(digits)
    ? UNKNOWN_PRICE
    : (PRICE_BY_CALLING_CODE[digits.slice(0, 3)] ??
      PRICE_BY_CALLING_CODE[digits.slice(0, 2)] ??
      PRICE_BY_CALLING_CODE[digits.slice(0, 1)] ??
      UNKNOWN_PRICE);
  return price * smsPartCount(body);
}

export function smsSpendMonth(now: Date = new Date()): string {
  return now.toISOString().slice(0, 7);
}

/**
 * Counts a message before it is sent; false when it would pass the limit for its purpose. One statement, so two
 * servers can never both take the last cents, and a refused message is never counted, not even for a moment.
 */
export async function reserveSmsSpend(message: SmsMessage, now: Date = new Date()): Promise<boolean> {
  const micro = Math.ceil(estimateSmsCostUsd(message.to, message.body) * MICRO);
  const limitUsd = message.purpose === "sos" ? SMS_MONTHLY_LIMIT_USD : SMS_NON_SOS_LIMIT_USD;
  const limit = limitUsd * MICRO;
  if (micro > limit) return false; // the month's first row is inserted without the WHERE below
  const month = smsSpendMonth(now);
  let rows: Array<{ micro: bigint }>;
  try {
    rows = await prisma.$queryRaw<Array<{ micro: bigint }>>`
      INSERT INTO "SmsSpend" ("month", "micro") VALUES (${month}, ${micro})
      ON CONFLICT ("month") DO UPDATE SET "micro" = "SmsSpend"."micro" + EXCLUDED."micro"
      WHERE "SmsSpend"."micro" + EXCLUDED."micro" <= ${limit}
      RETURNING "micro"`;
  } catch {
    console.error("[sms] the monthly count could not be written; nothing is sent");
    return false;
  }
  if (rows.length === 0) {
    if (message.purpose === "sos") await reportRefusedSos(month, now);
    return false;
  }
  const total = Number(rows[0].micro);
  for (const usd of [...SMS_WARNING_USD, SMS_NON_SOS_LIMIT_USD]) {
    if (total >= usd * MICRO && total - micro < usd * MICRO) {
      console.warn(JSON.stringify({ event: SMS_SPEND_EVENT, thresholdUsd: usd, month }));
    }
  }
  return true;
}

/** One alarm a month: from here on parents get no SOS texts, only the app alert and the email. */
async function reportRefusedSos(month: string, now: Date): Promise<void> {
  try {
    const { count } = await prisma.smsSpend.updateMany({
      where: { month, sosRefusedAt: null },
      data: { sosRefusedAt: now },
    });
    if (count === 0) return;
  } catch {
    // Not marked: an alarm too many is better than none.
  }
  console.error(JSON.stringify({ event: SMS_SOS_REFUSED_EVENT, limitUsd: SMS_MONTHLY_LIMIT_USD, month }));
}

/** Holds a real provider to the monthly limit. A refused message never reaches the provider. */
export class SpendLimitedSmsSender implements SmsSender {
  constructor(private readonly inner: SmsSender) {}

  get name(): string {
    return this.inner.name;
  }

  async send(message: SmsMessage): Promise<SmsResult> {
    if (!(await reserveSmsSpend(message))) {
      const kind = message.purpose === "sos" ? "sos" : "other";
      console.warn(`[sms] refused reason=monthly_spend_limit kind=${kind}`);
      return { status: "temporarily_failed", reason: "monthly_spend_limit" };
    }
    return this.inner.send(message);
  }
}
