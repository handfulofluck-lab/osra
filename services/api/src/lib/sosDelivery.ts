import { randomUUID } from "node:crypto";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { readAlertLocation } from "./alertLocation.js";
import { appPublicUrl, getEmailSender } from "./email/index.js";
import { normalizeEmailLocale, sosAlertEmail, sosSmsText, type Locale, type SosSmsPlace } from "./email/templates.js";
import { sosChildNameInFamily } from "./sosChildName.js";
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
  "sosPlan",
  "sosPressedAt",
  "sosArrivedLate",
] as const;

/** An SOS that arrives this long after the press is shown as late (#2027). */
export const SOS_LATE_AFTER_MS = 2 * 60_000;
/** The phones stop sending a queued SOS after 24 hours, so a longer wait can't be right. */
export const SOS_MAX_WAIT_MS = 24 * 60 * 60_000;

/**
 * Marks an SOS raised since the 24-hour repeats of #2027. One without it was raised by an older server and keeps
 * the old, short repeats, so an SOS from yesterday never starts ringing again because of a deploy.
 */
export const SOS_LONG_PLAN = 2;

const UUID_V4_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const DEFAULT_SOS_SMS_HOURLY_CAP = 10;
const MIN_SOS_SMS_HOURLY_CAP = 1;
/** Approved by Karim, 23 Dec 2026 (#2027): at most 10 texts per family an hour. A setting may only lower it. */
const MAX_SOS_SMS_HOURLY_CAP = 10;
const SMS_CAP_WINDOW_SECONDS = 3600;

export interface SosAlertLike {
  id: string;
  childId: string | null;
  category: string;
  createdAt?: Date | string;
  metadata?: unknown;
}

export interface SosRecipientParent {
  id: string;
  email: string;
  role: string;
  permissions: string[];
  /** Only a number the parent has verified is ever texted (ADR-0052). */
  phoneNumber?: string | null;
  phoneVerifiedAt?: Date | string | null;
  /** The language the parent's app shows; null until the app has reported it. */
  language?: string | null;
}

export type SosPhoneResolver = (parent: SosRecipientParent) => Promise<string | null> | string | null;

export interface SosOutOfBandOutcome {
  eligibleParents: number;
  emailSent: number;
  emailUnconfigured: number;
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

/**
 * #2027: SOS texts carry a child's name and location to a phone company, so they stay off until the security
 * review is done. Separate from `SMS_PROVIDER`, which also sends sign-in codes.
 */
export function sosSmsEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.SOS_SMS_ENABLED === "true";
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

/**
 * When the child pressed: the arrival minus `waitedMs`, how long the SOS waited on the phone. The phone measures it
 * with a clock that counts sleep and ignores changes of the time of day, and leaves it out after a restart. Without a
 * usable value the arrival counts and nothing says "late": an SOS never looks older than we know it is, because a
 * parent might hurry less. `tappedAt` is the phone's own time of day, which can be wrong, so it is not used here.
 */
function pressedFields(metadata: Record<string, unknown> | undefined, arrivedIso: string): Record<string, unknown> {
  const raw = metadata?.waitedMs;
  // Android sends its details as text, the iPhone may send a number.
  const waitedMs = typeof raw === "number" ? raw : typeof raw === "string" && /^\d{1,9}$/.test(raw) ? Number(raw) : NaN;
  if (!(waitedMs >= 0 && waitedMs <= SOS_MAX_WAIT_MS)) return {};
  return {
    sosPressedAt: new Date(Date.parse(arrivedIso) - waitedMs).toISOString(),
    ...(waitedMs >= SOS_LATE_AFTER_MS ? { sosArrivedLate: true } : {}),
  };
}

/** What {@link initialSosMetadata} stored about the press; `at` is null when only the arrival is known. */
export function readSosPressed(metadata: unknown): { at: string | null; late: boolean } {
  const raw = typeof metadata === "object" && metadata !== null ? (metadata as Record<string, unknown>) : {};
  const at = typeof raw.sosPressedAt === "string" && !Number.isNaN(Date.parse(raw.sosPressedAt)) ? raw.sosPressedAt : null;
  return { at, late: at !== null && raw.sosArrivedLate === true };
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
    sosPlan: SOS_LONG_PLAN,
    ...pressedFields(metadata, nowIso),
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

export function hasLongSosPlan(metadata: unknown): boolean {
  return typeof metadata === "object" && metadata !== null && (metadata as Record<string, unknown>).sosPlan === SOS_LONG_PLAN;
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

export interface SosPosition {
  lat: number;
  lng: number;
  /** When the phone was there; null when the alert does not say. */
  takenAt: Date | null;
}

/**
 * SOS SMS body in one language, or English then Arabic when the parent's language is unknown. Pass
 * `location: null` for a parent who may not see it. A position goes out as a map link only with the time it was
 * taken: an old one without a time can send a parent to the wrong place (security review, #2027).
 */
export function buildSosSmsBody(
  opts: {
    /** As `sosChildName` returns it. */
    childName?: string | null;
    location?: SosPosition | null;
    mayCarryLink?: boolean;
    timeZone?: string | null;
    now?: Date;
  },
  locale: Locale = "both",
): string {
  const { location } = opts;
  let place: SosSmsPlace = null;
  if (location) {
    place =
      location.takenAt && opts.mayCarryLink !== false
        ? {
            mapUrl: `https://maps.google.com/?q=${location.lat.toFixed(5)},${location.lng.toFixed(5)}`,
            takenAt: location.takenAt,
            timeZone: opts.timeZone,
            now: opts.now ?? new Date(),
          }
        : "in_app";
  }
  return sosSmsText({ childName: opts.childName?.trim() || null, place }, locale);
}

/**
 * Turkish carriers block or mask texts that contain a link since 1 April 2026 (AWS, "Turkey sender ID
 * registration"), and Malaysian ones since 1 September 2024 (Twilio's SMS guidelines for Malaysia). The text then says that the app shows the place, and the email still carries it.
 */
export function smsMayCarryLink(e164: string): boolean {
  return !e164.startsWith("+90") && !e164.startsWith("+60");
}

function canRecipientSeeLocation(parent: Pick<SosRecipientParent, "role" | "permissions">): boolean {
  return parent.role !== "guardian" || parent.permissions.includes("location");
}

const SMS_IDEMPOTENCY_TTL_SECONDS = 24 * 3600;
export const FALLBACK_MAX_ENTRIES = 1000;

/**
 * In-process bounded fallback when Redis is transiently unavailable:
 * - Preserves per-replica hourly SMS spend cap (`SOS_SMS_HOURLY_CAP_PER_FAMILY`) and single-shot
 *   `(alertId, parentId)` deduplication so a Redis outage cannot open unbounded SMS pumping.
 * - For a steady set of `N` API replicas with retained in-process buckets, worst-case aggregate
 *   fleet spend during a Redis outage is bounded by `N x SOS_SMS_HOURLY_CAP_PER_FAMILY` per family
 *   per hour. Task restarts reset local in-process maps; the AWS SNS account/provider spend limit
 *   (with `DisabledSmsSender` currently keeping provider sends off) remains the outer hard bound.
 * - Capacity pressure NEVER clears unexpired entries: at `FALLBACK_MAX_ENTRIES`, only expired
 *   entries are pruned first; if all `FALLBACK_MAX_ENTRIES` entries remain unexpired, new families
 *   or alert keys fail closed (`return false`) rather than evicting or wiping active caps/dedupe.
 * - Reminder sweeps (`jobs/sosReminder.ts`) fail closed when Redis is unavailable so multiple
 *   replicas never amplify reminder pushes during a Redis outage.
 * - When `SmsSender` returns `temporarily_failed` (or throws), the SOS alert row, push, and email
 *   are already dispatched; the only later try is the scheduled second text, and `outcome.smsAccepted`
 *   stays 0 while `outcome.smsTemporarilyFailed` increments so dispatched SOS vs provider-accepted
 *   SMS are always distinguishable.
 */
const fallbackHourlyBuckets = new Map<string, { windowStartMs: number; count: number }>();
const fallbackSmsSentKeys = new Map<string, number>();

export function resetSosDeliveryFallbackState(): void {
  fallbackHourlyBuckets.clear();
  fallbackSmsSentKeys.clear();
}

function pruneExpiredFallbackHourlyBuckets(nowMs: number, windowMs: number): void {
  for (const [k, v] of fallbackHourlyBuckets) {
    if (nowMs - v.windowStartMs >= windowMs) {
      fallbackHourlyBuckets.delete(k);
    }
  }
}

function pruneExpiredFallbackSmsSentKeys(nowMs: number): void {
  for (const [k, expiresAtMs] of fallbackSmsSentKeys) {
    if (expiresAtMs <= nowMs) {
      fallbackSmsSentKeys.delete(k);
    }
  }
}

function consumeFallbackSmsBudget(familyId: string, cap: number, nowMs: number = Date.now()): boolean {
  const windowMs = SMS_CAP_WINDOW_SECONDS * 1000;
  const existing = fallbackHourlyBuckets.get(familyId);
  if (existing) {
    if (nowMs - existing.windowStartMs >= windowMs) {
      fallbackHourlyBuckets.set(familyId, { windowStartMs: nowMs, count: 1 });
      return 1 <= cap;
    }
    existing.count += 1;
    return existing.count <= cap;
  }
  if (fallbackHourlyBuckets.size >= FALLBACK_MAX_ENTRIES) {
    pruneExpiredFallbackHourlyBuckets(nowMs, windowMs);
    if (fallbackHourlyBuckets.size >= FALLBACK_MAX_ENTRIES) {
      // Hard bound: never wipe unexpired buckets; fail closed when the fallback table is saturated.
      return false;
    }
  }
  fallbackHourlyBuckets.set(familyId, { windowStartMs: nowMs, count: 1 });
  return 1 <= cap;
}

function claimFallbackSmsIdempotency(key: string, nowMs: number = Date.now()): boolean {
  const ttlMs = SMS_IDEMPOTENCY_TTL_SECONDS * 1000;
  const existingExpiry = fallbackSmsSentKeys.get(key);
  if (existingExpiry !== undefined) {
    if (existingExpiry > nowMs) return false;
    fallbackSmsSentKeys.set(key, nowMs + ttlMs);
    return true;
  }
  if (fallbackSmsSentKeys.size >= FALLBACK_MAX_ENTRIES) {
    pruneExpiredFallbackSmsSentKeys(nowMs);
    if (fallbackSmsSentKeys.size >= FALLBACK_MAX_ENTRIES) {
      // Hard bound: never wipe unexpired dedupe keys; fail closed when the fallback table is saturated.
      return false;
    }
  }
  fallbackSmsSentKeys.set(key, nowMs + ttlMs);
  return true;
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
    return consumeFallbackSmsBudget(familyId, cap);
  }
}

async function claimSosSmsIdempotency(alertId: string, parentId: string, attempt: number): Promise<boolean> {
  const sendId = `${alertId}:${parentId}${attemptSuffix(attempt)}`;
  try {
    const res = await getRedis().set(
      `sos:sms:sent:${sendId}`,
      "1",
      "EX",
      SMS_IDEMPOTENCY_TTL_SECONDS,
      "NX",
    );
    return res === "OK";
  } catch {
    return claimFallbackSmsIdempotency(sendId);
  }
}

/**
 * Canonical monotonic Parent-client receiver contract for SOS realtime events (#1305 Item 10).
 *
 * Because an in-flight `sos_reminder` frame can cross on the wire with a parent's dismissal
 * (`sos_dismissed`), every `alertId` in `dismissedAlertIds` is terminal: once dismissed (locally or
 * via `sos_dismissed`), a delayed `sos_reminder` for the same `alertId` MUST NOT reopen the modal,
 * while a distinct new SOS `alertId` opens normally.
 */
export interface SosClientModalState {
  activeAlertIds: Set<string>;
  dismissedAlertIds: Set<string>;
}

export type SosRealtimeEvent =
  | { type: "sos_reminder"; payload: { alertId: string; childId: string; seq: number; sosDeliveryId: string } }
  | { type: "sos_dismissed"; payload: { alertId: string } };

export function createSosClientModalState(): SosClientModalState {
  return { activeAlertIds: new Set(), dismissedAlertIds: new Set() };
}

export function applySosRealtimeEvent(
  state: SosClientModalState,
  event: SosRealtimeEvent,
): SosClientModalState {
  const active = new Set(state.activeAlertIds);
  const dismissed = new Set(state.dismissedAlertIds);
  if (event.type === "sos_dismissed") {
    active.delete(event.payload.alertId);
    dismissed.add(event.payload.alertId);
    return { activeAlertIds: active, dismissedAlertIds: dismissed };
  }
  if (!dismissed.has(event.payload.alertId)) {
    active.add(event.payload.alertId);
  }
  return { activeAlertIds: active, dismissedAlertIds: dismissed };
}

/** One later email or text for an SOS nobody has dismissed (`jobs/sosReminder.ts`). */
export interface SosFollowUp {
  channel: "email" | "sms";
  /** 2 for the second message on that channel, 3 for the third. */
  attempt: number;
}

function attemptSuffix(attempt: number): string {
  return attempt > 1 ? `:${attempt}` : "";
}

/**
 * Fans an SOS out to eligible family parents over email and SMS, or sends one follow-up on one of them. Never throws: the alert row is
 * already committed and push/realtime run independently.
 */
export async function dispatchSosOutOfBandChannels(
  familyId: string,
  alert: SosAlertLike,
  childName?: string,
  env: NodeJS.ProcessEnv = process.env,
  followUp?: SosFollowUp,
): Promise<SosOutOfBandOutcome> {
  const attempt = followUp?.attempt ?? 1;
  const outcome: SosOutOfBandOutcome = {
    eligibleParents: 0,
    emailSent: 0,
    emailUnconfigured: 0,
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
        phoneNumber: true,
        phoneVerifiedAt: true,
        language: true,
      },
    })) as SosRecipientParent[];

    if (!Array.isArray(parents) || parents.length === 0) return outcome;
    outcome.eligibleParents = parents.length;

    const familyRow = (await prisma.family
      .findUnique({ where: { id: familyId }, select: { timezone: true } })
      .catch(() => null)) as { timezone?: string | null } | null;
    const familyTimeZone = familyRow?.timezone ?? null;

    const alertLocation = readAlertLocation(alert.metadata);
    const pressed = readSosPressed(alert.metadata);
    const triggeredAtIso =
      pressed.at ??
      (alert.createdAt instanceof Date
        ? alert.createdAt.toISOString()
        : typeof alert.createdAt === "string" && alert.createdAt.trim()
          ? alert.createdAt
          : new Date().toISOString());
    const position: SosPosition | null = alertLocation
      ? {
          lat: alertLocation.lat,
          lng: alertLocation.lng,
          takenAt:
            alertLocation.takenAt ??
            // The age was measured at the press. Counted back from the arrival it would make an old place look fresh.
            (alertLocation.ageSeconds !== undefined && pressed.at !== null
              ? new Date(Date.parse(triggeredAtIso) - alertLocation.ageSeconds * 1000)
              : null),
        }
      : null;
    const shownName = await sosChildNameInFamily(familyId, alert.childId, childName);
    const dashboardLink = `${appPublicUrl(env)}/dashboard`;
    const emailSender = getEmailSender(env);
    const smsSender = getSmsSender(env);

    await Promise.all(
      parents.map(async (parent) => {
        const allowLocation = canRecipientSeeLocation(parent);
        const scopedLocation = allowLocation ? position : null;

        const locale = normalizeEmailLocale(parent.language);

        // 1. SOS Email (urgent — bypasses DigestPrefs daily/weekly toggles)
        if (followUp?.channel !== "sms" && typeof parent.email === "string" && parent.email.trim()) {
          try {
            const msg = sosAlertEmail(parent.email.trim(), {
              childName: shownName ?? "",
              triggeredAtIso,
              pressTimeUnknown: pressed.at === null,
              arrivedLate: pressed.late,
              timeZone: familyTimeZone,
              location: scopedLocation,
              link: dashboardLink,
            }, locale);
            msg.idempotencyKey = `sos-email:${alert.id}:${parent.id}${attemptSuffix(attempt)}`;
            const res = await emailSender.send(msg);
            if (!res.ok) outcome.emailFailed += 1;
            else if (emailSender.name === "console" || res.delivered === false) outcome.emailUnconfigured += 1;
            else outcome.emailSent += 1;
          } catch {
            outcome.emailFailed += 1;
          }
        }

        // 2. SOS SMS (verified E.164 phone only; caller owns idempotency & per-family hourly cap)
        if (followUp?.channel === "email") return;
        if (!sosSmsEnabled(env)) {
          outcome.smsDisabled += 1;
          return;
        }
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
        const claimed = await claimSosSmsIdempotency(alert.id, parent.id, attempt);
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
            purpose: "sos",
            body: buildSosSmsBody(
              {
                childName: shownName,
                location: scopedLocation,
                mayCarryLink: smsMayCarryLink(verifiedPhone),
                timeZone: familyTimeZone,
              },
              locale,
            ),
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
      `[sos] out-of-band outcome eligible=${outcome.eligibleParents} emailSent=${outcome.emailSent} emailUnconfigured=${outcome.emailUnconfigured} emailFailed=${outcome.emailFailed} smsAccepted=${outcome.smsAccepted} smsDisabled=${outcome.smsDisabled} smsTempFail=${outcome.smsTemporarilyFailed} smsPermFail=${outcome.smsPermanentlyFailed} smsRateLimited=${outcome.smsRateLimited} smsDeduped=${outcome.smsDeduplicated} smsNoPhone=${outcome.smsSkippedNoPhone}`,
    );
    return outcome;
  } catch {
    console.error("[sos] out-of-band dispatch failed");
    return outcome;
  }
}
