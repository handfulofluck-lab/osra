import { randomUUID } from "node:crypto";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { readAlertLocation } from "./alertLocation.js";
import { appPublicUrl, getEmailSender } from "./email/index.js";
import { sosAlertEmail } from "./email/templates.js";
import { getSmsSender, normalizeE164Phone, type SmsResult } from "./sms/index.js";

/**
 * Multi-channel SOS delivery & persistent push metadata (#1305 Item 10 server).
 *
 * Every new (non-deduplicated, non-held) SOS alert:
 * 1. Stamps an opaque server-issued v4 UUID (`sosDeliveryId`) + sequence (`sosDeliverySeq`)
 *    into `alert.metadata` so push payloads stay 100% content-free (#410) while carrying
 *    an opaque marker (`s: "1"`) and unique APNs collapse id per reminder until dismissed.
 * 2. Sends an urgent bilingual SOS email to every eligible parent (`owner`, `co-parent`,
 *    or `guardian` with `alerts`), omitting location coordinates for any guardian lacking
 *    `location` permission (ADR-0014 amendment, decision 3).
 * 3. Sends a transactional guardian SOS SMS via the shared `SmsSender` seam to every
 *    eligible parent with a verified E.164 phone number, bounded by a per-family hourly
 *    Redis cap to prevent SMS pumping.
 */

export const SOS_RESERVED_METADATA_FIELDS = [
  "sosDeliveryId",
  "sosDeliverySeq",
  "sosLastRemindedAt",
  "sosRemindedCount",
] as const;

const UUID_V4_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const DEFAULT_SOS_SMS_HOURLY_CAP = 10;
const MIN_SOS_SMS_HOURLY_CAP = 1;
const MAX_SOS_SMS_HOURLY_CAP = 50;
const SMS_CAP_WINDOW_SECONDS = 3600;
const MAX_SMS_CHILD_NAME = 40;

export interface SosAlertLike {
  id: string;
  childId: string;
  category: string;
  createdAt?: Date | string;
  metadata?: unknown;
}

export interface SosRecipientParent {
  id: string;
  email: string;
  role: string;
  permissions: string[];
  /** Optional verified phone fields (populated once Item 13 adds them to Parent, or via resolver). */
  phoneNumber?: string | null;
  phoneVerifiedAt?: Date | string | null;
}

export type SosPhoneResolver = (parent: SosRecipientParent) => Promise<string | null> | string | null;

export interface SosOutOfBandOutcome {
  eligibleParents: number;
  emailSent: number;
  emailFailed: number;
  smsAccepted: number;
  smsDisabled: number;
  smsTemporarilyFailed: number;
  smsPermanentlyFailed: number;
  smsRateLimited: number;
  smsSkippedNoPhone: number;
  smsDeduplicated: number;
}

function defaultPhoneResolver(parent: SosRecipientParent): string | null {
  if (!parent.phoneVerifiedAt) return null;
  return normalizeE164Phone(parent.phoneNumber);
}

let phoneResolver: SosPhoneResolver = defaultPhoneResolver;

export function setSosPhoneResolver(resolver: SosPhoneResolver | null): void {
  phoneResolver = resolver ?? defaultPhoneResolver;
}

export function sosSmsHourlyCap(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SOS_SMS_HOURLY_CAP_PER_FAMILY);
  if (!Number.isFinite(raw)) return DEFAULT_SOS_SMS_HOURLY_CAP;
  return Math.max(MIN_SOS_SMS_HOURLY_CAP, Math.min(MAX_SOS_SMS_HOURLY_CAP, Math.floor(raw)));
}

export function stripReservedSosMetadata(
  metadata: Record<string, unknown> | undefined,
): Record<string, unknown> | undefined {
  if (!metadata) return metadata;
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(metadata)) {
    if (!(SOS_RESERVED_METADATA_FIELDS as readonly string[]).includes(k)) {
      out[k] = v;
    }
  }
  return out;
}

/** Stamps initial server-owned SOS delivery fields onto a new SOS alert's metadata. */
export function initialSosMetadata(
  metadata: Record<string, unknown> | undefined,
  nowIso: string = new Date().toISOString(),
  deliveryId: string = randomUUID(),
): Record<string, unknown> {
  return {
    ...(stripReservedSosMetadata(metadata) ?? {}),
    sosDeliveryId: deliveryId,
    sosDeliverySeq: 1,
    sosLastRemindedAt: nowIso,
    sosRemindedCount: 0,
  };
}

/** Parses server-stamped SOS delivery metadata, returning null if absent or malformed. */
export function readSosDeliveryMetadata(metadata: unknown): {
  deliveryId: string;
  seq: number;
  lastRemindedAt: string | null;
  remindedCount: number;
} | null {
  if (typeof metadata !== "object" || metadata === null || Array.isArray(metadata)) return null;
  const raw = metadata as Record<string, unknown>;
  const deliveryId = raw.sosDeliveryId;
  const seq = raw.sosDeliverySeq;
  if (typeof deliveryId !== "string" || deliveryId.length !== 36 || !UUID_V4_RE.test(deliveryId)) return null;
  if (typeof seq !== "number" || !Number.isSafeInteger(seq) || seq < 1) return null;
  const lastRemindedAt = typeof raw.sosLastRemindedAt === "string" ? raw.sosLastRemindedAt : null;
  const remindedCount =
    typeof raw.sosRemindedCount === "number" && Number.isSafeInteger(raw.sosRemindedCount) && raw.sosRemindedCount >= 0
      ? raw.sosRemindedCount
      : seq - 1;
  return { deliveryId, seq, lastRemindedAt, remindedCount };
}

/** Advances SOS delivery metadata with a fresh opaque v4 UUID for the next unacknowledged reminder push. */
export function nextSosReminderMetadata(
  metadata: unknown,
  nowIso: string = new Date().toISOString(),
  deliveryId: string = randomUUID(),
): Record<string, unknown> {
  const base =
    typeof metadata === "object" && metadata !== null && !Array.isArray(metadata)
      ? (metadata as Record<string, unknown>)
      : {};
  const current = readSosDeliveryMetadata(base);
  const nextSeq = (current?.seq ?? 1) + 1;
  const nextRemindedCount = (current?.remindedCount ?? 0) + 1;
  return {
    ...base,
    sosDeliveryId: deliveryId,
    sosDeliverySeq: nextSeq,
    sosLastRemindedAt: nowIso,
    sosRemindedCount: nextRemindedCount,
  };
}

function clipChildName(name: string | undefined): string {
  const trimmed = (name ?? "").trim();
  if (!trimmed) return "Your child";
  const pts = Array.from(trimmed);
  return pts.length > MAX_SMS_CHILD_NAME ? pts.slice(0, MAX_SMS_CHILD_NAME).join("") : pts.join("");
}

/** Concise transactional guardian SOS SMS body (bilingual, never includes coordinates unless permitted). */
export function buildSosSmsBody(opts: {
  childName?: string;
  location?: { lat: number; lng: number } | null;
}): string {
  const name = clipChildName(opts.childName);
  const locEn = opts.location
    ? ` Location: ${opts.location.lat.toFixed(5)}, ${opts.location.lng.toFixed(5)}.`
    : "";
  const locAr = opts.location
    ? ` الموقع: ${opts.location.lat.toFixed(5)}, ${opts.location.lng.toFixed(5)}.`
    : "";
  return `OSRA SOS: ${name} pressed SOS.${locEn} Open OSRA now. | أسرة استغاثة: أرسل ${name} نداء استغاثة.${locAr} افتح تطبيق أسرة الآن.`;
}

function canRecipientSeeLocation(parent: Pick<SosRecipientParent, "role" | "permissions">): boolean {
  return parent.role !== "guardian" || parent.permissions.includes("location");
}

async function consumeSosSmsBudget(familyId: string, env: NodeJS.ProcessEnv): Promise<boolean> {
  const cap = sosSmsHourlyCap(env);
  try {
    const redis = getRedis();
    const key = `sos:sms:hour:${familyId}`;
    const count = await redis.incr(key);
    if (count === 1) {
      await redis.expire(key, SMS_CAP_WINDOW_SECONDS);
    }
    return count <= cap;
  } catch {
    // Fail open for child-safety SOS when Redis is transiently unavailable; per-alert idempotency still applies.
    return true;
  }
}

const SMS_IDEMPOTENCY_TTL_SECONDS = 24 * 3600;

async function claimSosSmsIdempotency(alertId: string, parentId: string): Promise<boolean> {
  try {
    const res = await getRedis().set(
      `sos:sms:sent:${alertId}:${parentId}`,
      "1",
      "EX",
      SMS_IDEMPOTENCY_TTL_SECONDS,
      "NX",
    );
    return res === "OK";
  } catch {
    // Fail open for child-safety SOS when Redis is transiently unavailable.
    return true;
  }
}

/**
 * Fans an SOS out to eligible family parents over email and SMS. Never throws: the alert row is
 * already committed and push/realtime run independently.
 */
export async function dispatchSosOutOfBandChannels(
  familyId: string,
  alert: SosAlertLike,
  childName?: string,
  env: NodeJS.ProcessEnv = process.env,
): Promise<SosOutOfBandOutcome> {
  const outcome: SosOutOfBandOutcome = {
    eligibleParents: 0,
    emailSent: 0,
    emailFailed: 0,
    smsAccepted: 0,
    smsDisabled: 0,
    smsTemporarilyFailed: 0,
    smsPermanentlyFailed: 0,
    smsRateLimited: 0,
    smsSkippedNoPhone: 0,
    smsDeduplicated: 0,
  };

  if (!alert || alert.category !== "sos") return outcome;

  try {
    const parents = (await prisma.parent.findMany({
      where: {
        familyId,
        OR: [{ role: { not: "guardian" } }, { role: "guardian", permissions: { has: "alerts" } }],
      },
      select: {
        id: true,
        email: true,
        role: true,
        permissions: true,
      },
    })) as SosRecipientParent[];

    if (!Array.isArray(parents) || parents.length === 0) return outcome;
    outcome.eligibleParents = parents.length;

    const alertLocation = readAlertLocation(alert.metadata);
    const triggeredAtIso =
      alert.createdAt instanceof Date
        ? alert.createdAt.toISOString()
        : typeof alert.createdAt === "string" && alert.createdAt.trim()
          ? alert.createdAt
          : new Date().toISOString();
    const dashboardLink = `${appPublicUrl(env)}/dashboard`;
    const emailSender = getEmailSender(env);
    const smsSender = getSmsSender(env);

    await Promise.all(
      parents.map(async (parent) => {
        const allowLocation = canRecipientSeeLocation(parent);
        const scopedLocation = allowLocation && alertLocation ? { lat: alertLocation.lat, lng: alertLocation.lng } : null;

        // 1. SOS Email (urgent — bypasses DigestPrefs daily/weekly toggles)
        if (typeof parent.email === "string" && parent.email.trim()) {
          try {
            const msg = sosAlertEmail(parent.email.trim(), {
              childName: childName ?? "",
              triggeredAtIso,
              location: scopedLocation,
              link: dashboardLink,
            });
            msg.idempotencyKey = `sos-email:${alert.id}:${parent.id}`;
            const res = await emailSender.send(msg);
            if (res.ok) outcome.emailSent += 1;
            else outcome.emailFailed += 1;
          } catch {
            outcome.emailFailed += 1;
          }
        }

        // 2. SOS SMS (verified E.164 phone only; caller owns idempotency & per-family hourly cap)
        let verifiedPhone: string | null = null;
        try {
          const resolved = await phoneResolver(parent);
          verifiedPhone = normalizeE164Phone(resolved);
        } catch {
          verifiedPhone = null;
        }
        if (!verifiedPhone) {
          outcome.smsSkippedNoPhone += 1;
          return;
        }
        const claimed = await claimSosSmsIdempotency(alert.id, parent.id);
        if (!claimed) {
          outcome.smsDeduplicated += 1;
          return;
        }
        const withinCap = await consumeSosSmsBudget(familyId, env);
        if (!withinCap) {
          outcome.smsRateLimited += 1;
          return;
        }
        try {
          const smsRes: SmsResult = await smsSender.send({
            to: verifiedPhone,
            body: buildSosSmsBody({ childName, location: scopedLocation }),
          });
          if (smsRes.status === "accepted") outcome.smsAccepted += 1;
          else if (smsRes.status === "disabled") outcome.smsDisabled += 1;
          else if (smsRes.status === "temporarily_failed") outcome.smsTemporarilyFailed += 1;
          else outcome.smsPermanentlyFailed += 1;
        } catch {
          outcome.smsTemporarilyFailed += 1;
        }
      }),
    );

    console.info(
      `[sos] out-of-band outcome eligible=${outcome.eligibleParents} emailSent=${outcome.emailSent} emailFailed=${outcome.emailFailed} smsAccepted=${outcome.smsAccepted} smsDisabled=${outcome.smsDisabled} smsTempFail=${outcome.smsTemporarilyFailed} smsPermFail=${outcome.smsPermanentlyFailed} smsRateLimited=${outcome.smsRateLimited} smsDeduped=${outcome.smsDeduplicated} smsNoPhone=${outcome.smsSkippedNoPhone}`,
    );
    return outcome;
  } catch {
    console.error("[sos] out-of-band dispatch failed");
    return outcome;
  }
}
