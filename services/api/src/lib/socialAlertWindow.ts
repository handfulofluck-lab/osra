import { createHmac, randomUUID } from "node:crypto";
import type { Alert, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { raiseAlert } from "./alerts.js";
import { notifyParentsOfAlert } from "./push/notify.js";
import { keepMostSerious } from "./concernTypes.js";
import {
  cleanName,
  findRepeated,
  personNoticesKey,
  readPersonNotices,
  readToldMessages,
  toldMessageKeys,
  writePersonNotices,
  writeToldMessages,
  type ToldMessage,
} from "./toldMessages.js";

/** Issue #1029: 10-minute alert throttle & aggregation window per (child, app, contact). */
export const SOCIAL_ALERT_WINDOW_SECONDS = 600;
export const SOCIAL_ALERT_WINDOW_MS = SOCIAL_ALERT_WINDOW_SECONDS * 1000;

/** Default budget a concurrent replica waits for `__pending__` before handing off to the deferred queue. */
export const DEFAULT_PENDING_WAIT_MS = 5_000;

/** #1349: maximum authoritative grouped SocialEvent IDs persisted on one Alert metadata row. */
export const MAX_GROUPED_SOURCE_EVENT_IDS = 25;

type SocialDirection = "inbound" | "outbound";

export function normalizeSocialDirection(value: unknown): SocialDirection | null {
  return value === "inbound" || value === "outbound" ? value : null;
}

function mergeSourceEventIds(
  existingMetaObj: Record<string, unknown>,
  incomingIds: Array<string | undefined>,
): string[] {
  const ordered: string[] = [];
  const seen = new Set<string>();
  const pushId = (raw: unknown) => {
    if (typeof raw !== "string") return;
    const trimmed = raw.trim();
    if (!trimmed || seen.has(trimmed)) return;
    seen.add(trimmed);
    ordered.push(trimmed);
  };
  if (Array.isArray(existingMetaObj.sourceEventIds)) {
    for (const id of existingMetaObj.sourceEventIds) pushId(id);
  }
  pushId(existingMetaObj.primarySocialEventId);
  pushId(existingMetaObj.latestSourceEventId);
  for (const id of incomingIds) pushId(id);
  if (ordered.length <= MAX_GROUPED_SOURCE_EVENT_IDS) return ordered;
  // Always keep primarySocialEventId at index 0 plus the newest remaining events.
  return [ordered[0]!, ...ordered.slice(-(MAX_GROUPED_SOURCE_EVENT_IDS - 1))];
}

/**
 * Issue #1061: staging-only switch — one push per flagged message instead of the 10-minute window.
 *
 * Karim asked to see how the own model judges each message during the 24 Nov test, so a message that
 * is folded into a window would otherwise be invisible until the summary. Card aggregation is unchanged:
 * the Alerts list still shows one card per contact with a running count; only the pushes multiply.
 * Production keeps the window: `scripts/check-production-taskdef.mjs` refuses this name outright.
 */
export function pushEveryMessageEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.SOCIAL_ALERT_PUSH_EVERY_MESSAGE === "true";
}

/**
 * Issue #1139 (Karim, 25 Nov): the first N flagged messages per (child, app) each push; after that the
 * rest are grouped into one summary push per window. Env `SOCIAL_ALERT_FIRST_PUSHES`, default 3, clamped
 * 1..20. A critical message or a severity step-up always pushes, budget or not.
 */
export const DEFAULT_SOCIAL_ALERT_FIRST_PUSHES = 3;
export function socialAlertFirstPushes(env: NodeJS.ProcessEnv = process.env): number {
  const n = Number.parseInt(env.SOCIAL_ALERT_FIRST_PUSHES ?? "", 10);
  if (!Number.isFinite(n)) return DEFAULT_SOCIAL_ALERT_FIRST_PUSHES;
  return Math.min(20, Math.max(1, n));
}

/**
 * ADR-0091 (#1430, Karim 25 Dec): so many different flagged messages of one person notify at once in ten minutes; the
 * rest wait for the summary. `noticesLeft` on the alert counts down. A summary takes the first place of the next ten
 * minutes. A person who only got into the summary because the places for new people were taken has none left.
 */
export const NOTICES_PER_PERSON = 3;

/** Rows from before ADR-0091: a person who was notified has the other two places. */
function noticesLeftOf(metadata: Record<string, unknown>, pushedCount: number): number {
  const left = metadata.noticesLeft;
  if (typeof left === "number" && Number.isSafeInteger(left)) return Math.min(NOTICES_PER_PERSON, Math.max(0, left));
  return pushedCount > 0 ? NOTICES_PER_PERSON - 1 : 0;
}

/** The highest count a parent reviewed (#1711), or 0. */
export function reviewedCountOf(metadata: Record<string, unknown> | null, flaggedCount: number): number {
  const reviewed = metadata?.reviewedFlaggedCount;
  return typeof reviewed === "number" && Number.isSafeInteger(reviewed) && reviewed > 0 && reviewed <= flaggedCount
    ? reviewed
    : 0;
}

/**
 * Issue #1139: the summary cadence, which is also the window length (a summary closes one window and
 * opens the next). Env `SOCIAL_ALERT_SUMMARY_MINUTES`, default 10, clamped 1..60. The exported
 * `SOCIAL_ALERT_WINDOW_*` constants stay as the 10-minute default.
 */
export function socialAlertSummaryMinutes(env: NodeJS.ProcessEnv = process.env): number {
  const n = Number.parseInt(env.SOCIAL_ALERT_SUMMARY_MINUTES ?? "", 10);
  if (!Number.isFinite(n)) return SOCIAL_ALERT_WINDOW_SECONDS / 60;
  return Math.min(60, Math.max(1, n));
}
export function socialAlertWindowSeconds(env: NodeJS.ProcessEnv = process.env): number {
  return socialAlertSummaryMinutes(env) * 60;
}
export function socialAlertWindowMs(env: NodeJS.ProcessEnv = process.env): number {
  return socialAlertWindowSeconds(env) * 1000;
}

/** Per-(child, app) push budget slot key (#1139). No contact in the key: the budget spans contacts. */
export function socialPushBudgetKey(childId: string, appName: string): string {
  return `social:push-budget:${childId}:${appName.trim().toLowerCase()}`;
}

/**
 * Take one slot of the (child, app) push budget (#1139). Each slot is its own `SET NX` with the window
 * TTL, so concurrent scans on several replicas can never hand out more than N slots, and the budget
 * refills once the window has been quiet. A Redis failure answers "push": a parent missing a first
 * alert is worse than one extra push.
 */
export async function takeSocialPushBudget(
  redis: ReturnType<typeof getRedis>,
  childId: string,
  appName: string,
  env: NodeJS.ProcessEnv = process.env,
): Promise<boolean> {
  const key = socialPushBudgetKey(childId, appName);
  const ttl = socialAlertWindowSeconds(env);
  const slots = socialAlertFirstPushes(env);
  try {
    for (let slot = 1; slot <= slots; slot += 1) {
      if ((await redis.set(`${key}:${slot}`, "1", "EX", ttl, "NX")) === "OK") return true;
    }
    // Budget used up: keep it closed while flagged messages keep coming, so a continuous conversation
    // stays grouped into summaries. It refills only after one quiet window (SET XX never re-creates a slot).
    for (let slot = 1; slot <= slots; slot += 1) {
      await redis.set(`${key}:${slot}`, "1", "EX", ttl, "XX");
    }
    return false;
  } catch {
    return true;
  }
}

/**
 * #1139: a summary push closes the (child, app) budget for one more window, so messages right after a
 * summary are grouped into the next summary instead of starting another run of first pushes.
 */
export async function holdSocialPushBudget(
  redis: ReturnType<typeof getRedis>,
  childId: string,
  appName: string,
  env: NodeJS.ProcessEnv = process.env,
): Promise<void> {
  const key = socialPushBudgetKey(childId, appName);
  const ttl = socialAlertWindowSeconds(env);
  const slots = socialAlertFirstPushes(env);
  for (let slot = 1; slot <= slots; slot += 1) {
    await redis.set(`${key}:${slot}`, "1", "EX", ttl).catch(() => undefined);
  }
}

/**
 * #1139: the delivery identity the parent app keys its notification on, set ONLY when a push actually
 * fires (a first-N push, a critical or step-up push, a summary). A silent in-place count update keeps the
 * previous pair, so the parent shows nothing new for it.
 */
export function nextPushDelivery(metadata: Record<string, unknown> | null | undefined, createdAt: string) {
  const previous = metadata?.pushDeliverySeq;
  const seq = typeof previous === "number" && Number.isSafeInteger(previous) && previous > 0 ? previous + 1 : 1;
  const delivery = { id: randomUUID(), seq, createdAt };
  const history: Array<typeof delivery> = [];
  if (Array.isArray(metadata?.pushDeliveries)) {
    for (const entry of metadata.pushDeliveries) {
      if (entry && typeof entry.id === "string" &&
          Number.isSafeInteger(entry.seq) && entry.seq > 0 && entry.seq < seq &&
          typeof entry.createdAt === "string") {
        history.push({ id: entry.id, seq: entry.seq, createdAt: entry.createdAt });
      }
    }
  }
  return {
    pushDeliveryId: delivery.id,
    pushDeliverySeq: seq,
    // A coalesced wake can recover the newest ten issued deliveries on this card.
    pushDeliveries: [...history.slice(-9), delivery],
  };
}

/** An event the parent was to be told about at once, and the delivery that told it. A search alert has no delivery. */
export interface EventNotice {
  eventId: string;
  pushDeliveryId?: string;
  pushDeliverySeq?: number;
}

/**
 * ADR-0089 (#1603): the alert notes which event was announced with which delivery. If the server stops before the push,
 * the next attempt sends exactly that one, whatever the alert did since. The last 20; IDs only.
 */
export function addEventNotices(
  metadata: Record<string, unknown> | null | undefined,
  eventIds: ReadonlyArray<string | undefined>,
  delivery?: { pushDeliveryId: string; pushDeliverySeq: number },
): { eventNotices?: EventNotice[] } {
  const added = eventIds.filter((id): id is string => Boolean(id)).map((eventId): EventNotice => ({
    eventId,
    ...(delivery ? { pushDeliveryId: delivery.pushDeliveryId, pushDeliverySeq: delivery.pushDeliverySeq } : {}),
  }));
  if (added.length === 0) return {};
  const previous = Array.isArray(metadata?.eventNotices) ? (metadata.eventNotices as EventNotice[]) : [];
  return { eventNotices: [...previous, ...added].slice(-20) };
}

export type SocialSeverity = "info" | "warning" | "critical";
export const SOCIAL_SEVERITY_RANK: Record<SocialSeverity, number> = { info: 0, warning: 1, critical: 2 };

export function normalizeSocialSeverity(value: unknown): SocialSeverity {
  return value === "info" || value === "warning" || value === "critical" ? value : "warning";
}

/**
 * Derive a domain-separated HMAC key from the API's existing classified secrets (`VAULT_KEY` or
 * `INTERNAL_HMAC_SECRET`), avoiding an extra unclassified env var in `check-production-taskdef.mjs`.
 */
export function getContactKeySalt(env: NodeJS.ProcessEnv = process.env): Buffer {
  const baseSecret = env.VAULT_KEY || env.INTERNAL_HMAC_SECRET;
  if (baseSecret) {
    return createHmac("sha256", baseSecret).update("osra:social-alert-contact-key:v1").digest();
  }
  if (env.NODE_ENV === "production") {
    throw new Error("VAULT_KEY or INTERNAL_HMAC_SECRET is required in production");
  }
  return Buffer.from("dev-social-alert-contact-salt", "utf8");
}

/**
 * Deterministic salted hash for a child+contact pair (issue #1029).
 *
 * Raw contact names must never appear in Redis throttle keys or server logs. Including `childId`
 * prevents cross-child correlation across keys, and an empty/missing contact maps to a dedicated
 * unknown sentinel bucket so unknown-contact bursts coalesce without colliding with named contacts.
 */
export function socialContactKey(
  childId: string,
  contact: string,
  env: NodeJS.ProcessEnv = process.env,
  contactUncertain = false,
  secondCopy = false,
): string {
  const normalized = contact.trim().toLowerCase();
  const token = normalized.length > 0 ? normalized : "\u0000unknown";
  return createHmac("sha256", getContactKeySalt(env))
    .update(`${childId}\u0000${token}${contactUncertain ? "\u0000uncertain" : ""}${secondCopy ? "\u0000second_copy" : ""}`)
    .digest("hex")
    .slice(0, 32);
}

/** Per-contact Redis throttle key: `social:alert:${childId}:${app}:${contactKey}` (#1029). */
export function socialAlertThrottleKey(
  childId: string,
  appName: string,
  contact: string,
  env: NodeJS.ProcessEnv = process.env,
  contactUncertain = false,
  secondCopy = false,
): string {
  const app = appName.trim().toLowerCase();
  return `social:alert:${childId}:${app}:${socialContactKey(childId, contact, env, contactUncertain, secondCopy)}`;
}

/** Per-window deferred observation queue key bound to the originating claimId (#1029, Codex 7119167276). */
export function socialAlertDeferredKey(throttleKey: string, claimId: string): string {
  return `${throttleKey}:deferred:${claimId}`;
}

export interface SocialWindowRedisState {
  alertId: string;
  claimId?: string;
  windowStartedAt: string;
  windowEndsAt: string;
  pushedSeverity: SocialSeverity;
}

export type SocialAlertContentKind = "content" | "message";

const CONTENT_APP_KEYS = new Set([
  "youtube",
  "youtube_kids",
  "com.google.android.youtube",
  "com.google.android.apps.youtube.kids",
]);

/**
 * #1798: Classify whether a social alert describes video/content activity (YouTube,
 * YouTube Kids, `search:*`, or explicit `contentKind`/`videoId`) vs chat messages.
 * Falls back to known content app keys so legacy alerts written without `source` or
 * `contentKind` metadata still render accurate content wording.
 */
export function socialAlertContentKind(input: {
  appName?: string | null;
  source?: string | null;
  contentKind?: unknown;
  videoId?: unknown;
}): SocialAlertContentKind {
  const explicit = typeof input.contentKind === "string" ? input.contentKind.trim().toLowerCase() : "";
  if (explicit === "content") return "content";
  if (explicit === "message") return "message";
  if (typeof input.videoId === "string" && input.videoId.trim().length > 0) return "content";
  const app = typeof input.appName === "string" ? input.appName.trim().toLowerCase() : "";
  if (CONTENT_APP_KEYS.has(app) || app.startsWith("search:")) return "content";
  return "message";
}

/** Human-readable display label for server-side English fallback alert bodies (#1798). */
export function socialAlertDisplayApp(appName: string, secondCopy = false): string {
  const key = appName.trim().toLowerCase();
  const base =
    key === "youtube" || key === "com.google.android.youtube"
      ? "YouTube"
      : key === "youtube_kids" || key === "com.google.android.apps.youtube.kids"
        ? "YouTube Kids"
        : appName;
  return secondCopy ? `${base} (second copy)` : base;
}

/** Server-side English compatibility-floor body for initial and grouped social alerts (#1798). */
export function formatSocialAlertBody(input: {
  count: number;
  displayApp: string;
  contact?: string;
  contentKind: SocialAlertContentKind;
  isInitial?: boolean;
}): string {
  if (input.contentKind === "content") {
    return `Concerning content on ${input.displayApp}`;
  }
  if (input.isInitial) {
    return `${input.contact || "A contact"} sent a flagged message on ${input.displayApp}`;
  }
  return `${input.count} concerning messages on ${input.displayApp}`;
}

export interface SocialWindowMetadata {
  app: string;
  contact: string;
  contactKey: string;
  secondCopy?: boolean;
  source?: string;
  contentKind?: SocialAlertContentKind;
  windowClaimId?: string;
  concernTypes: string[];
  flaggedCount: number;
  latestAt: string;
  latestSourceEventId?: string;
  windowStartedAt: string;
  windowEndsAt: string;
  pushedCount: number;
  pushedSeverity: SocialSeverity;
  summaryPending: boolean;
  summaryPushed: boolean;
  summaryDelta?: number;
  summaryPushedAt?: string;
  providerOutcomes?: Record<string, unknown>;
}

/** Parse window aggregation fields out of an `Alert.metadata` JSON blob; null if not a #1029 window row. */
export function parseSocialWindowMetadata(raw: unknown): SocialWindowMetadata | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const m = raw as Record<string, unknown>;
  if (typeof m.app !== "string" || typeof m.windowEndsAt !== "string") return null;
  const flaggedCount = typeof m.flaggedCount === "number" && Number.isFinite(m.flaggedCount) && m.flaggedCount >= 1
    ? Math.floor(m.flaggedCount)
    : 1;
  const pushedCount = typeof m.pushedCount === "number" && Number.isFinite(m.pushedCount) && m.pushedCount >= 0
    ? Math.floor(m.pushedCount)
    : 1;
  return {
    app: m.app,
    contact: typeof m.contact === "string" ? m.contact : "",
    contactKey: typeof m.contactKey === "string" ? m.contactKey : "",
    ...(m.secondCopy === true ? { secondCopy: true } : {}),
    ...(typeof m.source === "string" && m.source.length > 0 ? { source: m.source } : {}),
    ...(m.contentKind === "content" || m.contentKind === "message" ? { contentKind: m.contentKind } : {}),
    ...(typeof m.windowClaimId === "string" && m.windowClaimId.length > 0 ? { windowClaimId: m.windowClaimId } : {}),
    concernTypes: Array.isArray(m.concernTypes) ? m.concernTypes.filter((x): x is string => typeof x === "string") : [],
    flaggedCount,
    latestAt: typeof m.latestAt === "string" ? m.latestAt : (typeof m.windowStartedAt === "string" ? m.windowStartedAt : m.windowEndsAt),
    ...(typeof m.latestSourceEventId === "string" ? { latestSourceEventId: m.latestSourceEventId } : {}),
    windowStartedAt: typeof m.windowStartedAt === "string" ? m.windowStartedAt : m.windowEndsAt,
    windowEndsAt: m.windowEndsAt,
    pushedCount,
    pushedSeverity: normalizeSocialSeverity(m.pushedSeverity),
    summaryPending: m.summaryPending === true,
    summaryPushed: m.summaryPushed === true,
    ...(typeof m.summaryDelta === "number" ? { summaryDelta: m.summaryDelta } : {}),
    ...(typeof m.summaryPushedAt === "string" ? { summaryPushedAt: m.summaryPushedAt } : {}),
    ...(m.providerOutcomes && typeof m.providerOutcomes === "object" && !Array.isArray(m.providerOutcomes)
      ? { providerOutcomes: m.providerOutcomes as Record<string, unknown> }
      : {}),
  };
}

const PENDING_PREFIX = "__pending__:";

/**
 * The ids of the messages the next summary is about, or null when one of them can't be named. Rows from before ADR-0091
 * don't keep them: there every message after the first `pushedCount` was waiting.
 */
export function waitingSourceEventIds(
  metadata: Record<string, unknown> | null,
  flaggedCount: number,
  coveredCount: number,
): string[] | null {
  const strings = (value: unknown) =>
    Array.isArray(value) ? value.filter((id): id is string => typeof id === "string" && id.length > 0) : [];
  const waiting = flaggedCount - coveredCount;
  if (metadata && "waitingSourceEventIds" in metadata) {
    const ids = strings(metadata.waitingSourceEventIds);
    return ids.length === waiting ? ids : null;
  }
  const all = strings(metadata?.sourceEventIds);
  return all.length === flaggedCount ? all.slice(coveredCount) : null;
}

function parsePendingClaimId(raw: string | null): string | null {
  if (!raw || !raw.startsWith(PENDING_PREFIX)) return null;
  const id = raw.slice(PENDING_PREFIX.length);
  return id.length > 0 ? id : null;
}

/**
 * Atomic handoff when a second replica waits out the pending budget while replica 1 is still
 * inserting the initial alert row (Redis 5.0.14 compatible; Codex #1033 review 7117292252).
 *
 * - If `KEYS[1]` still holds `__pending__`: appends the structured observation (no message text or
 *   contact name) onto `KEYS[2]` (`${throttleKey}:deferred`) and returns `'DEFERRED'`.
 * - Otherwise returns the current `KEYS[1]` value (the committed window JSON or `''` if released)
 *   without touching `KEYS[2]`, so replica 2 updates the row directly or re-claims.
 */
export const SOCIAL_PENDING_DEFER_SCRIPT = `
local cur = redis.call('GET', KEYS[1])
if cur == ARGV[1] then
  redis.call('RPUSH', KEYS[2], ARGV[2])
  redis.call('EXPIRE', KEYS[2], tonumber(ARGV[3]))
  return 'DEFERRED'
end
return cur or ''
`;

/**
 * Atomic publish-and-drain called by the creator replica right after `raiseAlert` commits
 * (Redis 5.0.14 compatible). Serializes with `SOCIAL_PENDING_DEFER_SCRIPT` on Redis's single thread:
 * every concurrent observation either lands in `KEYS[2]` before publish (and is returned here for
 * immediate folding) or sees the published JSON in `KEYS[1]` and updates the row directly via CAS.
 */
export const SOCIAL_PENDING_PUBLISH_AND_PEEK_SCRIPT = `
redis.call('SET', KEYS[1], ARGV[1], 'EX', tonumber(ARGV[2]))
return redis.call('LRANGE', KEYS[2], 0, -1)
`;

/**
 * Trim the exact prefix of deferred entries whose database update has already committed
 * (Redis 5.0.14 compatible; Codex #1033 review 7118711880). Leaves concurrently appended items intact.
 */
export const SOCIAL_PENDING_ACK_SCRIPT = `
local n = tonumber(ARGV[1])
if n and n > 0 then
  redis.call('LTRIM', KEYS[1], n, -1)
end
return redis.call('LLEN', KEYS[1])
`;

/** Release a `__pending__` claim only if it is still ours (avoids deleting another replica's state). */
export const SOCIAL_PENDING_RELEASE_SCRIPT = `
if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1])
end
return 0
`;

export function normalizeSenderIsService(raw: unknown): boolean | null {
  return typeof raw === "boolean" ? raw : null;
}

/** When a message was written by its app's own time, or, when only that is known, when the phone read it. */
export interface MessageTime {
  at: string;
  kind: "written" | "read";
}

/** The time of a stored message for its parent, or undefined when the phone gave none. */
export function messageTimeOf(event: { writtenAt?: Date | null; capturedAt?: Date | null } | null | undefined): MessageTime | undefined {
  if (event?.writtenAt) return { at: event.writtenAt.toISOString(), kind: "written" };
  if (event?.capturedAt) return { at: event.capturedAt.toISOString(), kind: "read" };
  return undefined;
}

export function parseMessageTime(raw: unknown): MessageTime | undefined {
  const m = raw as Partial<MessageTime> | null | undefined;
  if (typeof m?.at !== "string" || !Number.isFinite(Date.parse(m.at)) || (m.kind !== "written" && m.kind !== "read")) return undefined;
  return { at: new Date(m.at).toISOString(), kind: m.kind };
}

/**
 * The time of the newest message of an alert, by the messages' own times and not by the order they arrived in: a phone
 * that was offline sends old ones late. Undefined as soon as one message has no time, because then nobody knows.
 */
export function newestMessageTime(times: Array<MessageTime | undefined>): MessageTime | undefined {
  let newest = times[0];
  for (const time of times) {
    if (!time || !newest) return undefined;
    if (time.at > newest.at) newest = time;
  }
  return newest;
}

export interface DeferredSocialObservation {
  /** Opaque per-observation id for idempotent replay across post-commit crashes (zero PII). */
  id?: string;
  /** Originating window claim id binding this entry strictly to one alert window. */
  claimId?: string;
  severity: SocialSeverity;
  concernTypes: string[];
  observedAt: string;
  sourceEventId?: string;
  flaggedDirection?: SocialDirection | null;
  /** #1575: boolean reported from raw Full SMS sender address, or null when absent. */
  senderIsService?: boolean | null;
  attribution?: Record<string, unknown>;
  /** When the message was written, or when the phone read it. Absent when neither is known. */
  message?: MessageTime;
  /** ADR-0091: these words were told in the last ten minutes. "louder" when this read is more serious than that. */
  repeat?: "same" | "louder";
  /** ADR-0096: see [mayBeOlder]. */
  maybeOlder?: boolean;
}

function parseDeferredObservation(raw: unknown): DeferredSocialObservation | null {
  if (typeof raw !== "string") return null;
  try {
    const parsed = JSON.parse(raw) as Partial<DeferredSocialObservation>;
    if (typeof parsed.observedAt !== "string") return null;
    return {
      ...(typeof parsed.id === "string" && parsed.id.length > 0 ? { id: parsed.id } : {}),
      ...(typeof parsed.claimId === "string" && parsed.claimId.length > 0 ? { claimId: parsed.claimId } : {}),
      severity: normalizeSocialSeverity(parsed.severity),
      concernTypes: Array.isArray(parsed.concernTypes)
        ? parsed.concernTypes.filter((x): x is string => typeof x === "string")
        : [],
      observedAt: parsed.observedAt,
      ...(typeof parsed.sourceEventId === "string" ? { sourceEventId: parsed.sourceEventId } : {}),
      flaggedDirection: normalizeSocialDirection(parsed.flaggedDirection),
      senderIsService: normalizeSenderIsService(parsed.senderIsService),
      ...(parsed.attribution && typeof parsed.attribution === "object" && !Array.isArray(parsed.attribution)
        ? { attribution: parsed.attribution as Record<string, unknown> }
        : {}),
      ...(parseMessageTime(parsed.message) ? { message: parseMessageTime(parsed.message) } : {}),
      ...(parsed.repeat === "same" || parsed.repeat === "louder" ? { repeat: parsed.repeat } : {}),
      ...(parsed.maybeOlder === true ? { maybeOlder: true } : {}),
    };
  } catch {
    return null;
  }
}

async function ackDeferredEntries(redis: ReturnType<typeof getRedis>, deferredKey: string, count: number): Promise<void> {
  if (count <= 0) return;
  await redis.eval(SOCIAL_PENDING_ACK_SCRIPT, 1, deferredKey, String(count)).catch(() => undefined);
}

async function peekDeferredEntries(
  redis: ReturnType<typeof getRedis>,
  deferredKey: string,
): Promise<{ rawCount: number; observations: DeferredSocialObservation[] }> {
  const r = redis as unknown as { lrange?: (k: string, s: number, e: number) => Promise<string[]> };
  if (typeof r.lrange !== "function") return { rawCount: 0, observations: [] };
  const rawList = await r.lrange(deferredKey, 0, -1).catch(() => null);
  if (!Array.isArray(rawList) || rawList.length === 0) return { rawCount: 0, observations: [] };
  return {
    rawCount: rawList.length,
    observations: rawList.map(parseDeferredObservation).filter((x): x is DeferredSocialObservation => x !== null),
  };
}

const PENDING_BACKOFF_STEPS_MS = [15, 25, 40, 60, 100, 150, 200] as const;

/**
 * Serialize in-process updates for the same `(childId, app, contactKey)` so concurrent items inside a
 * batched `/v1/social/scan` (`Promise.all`) never lose an increment, while distinct contacts/apps keep
 * running concurrently.
 */
const keyLocks = new Map<string, Promise<void>>();

async function withThrottleKeyLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const prev = keyLocks.get(key) ?? Promise.resolve();
  let release!: () => void;
  const next = new Promise<void>((resolve) => {
    release = resolve;
  });
  const chained = prev.then(() => next);
  keyLocks.set(key, chained);
  await prev;
  try {
    return await fn();
  } finally {
    release();
    if (keyLocks.get(key) === chained) {
      keyLocks.delete(key);
    }
  }
}

function parseRedisWindowState(raw: string | null): SocialWindowRedisState | null {
  if (!raw || raw === "__pending__" || raw.startsWith(PENDING_PREFIX)) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<SocialWindowRedisState>;
    if (typeof parsed.alertId !== "string" || !parsed.alertId) return null;
    return {
      alertId: parsed.alertId,
      ...(typeof parsed.claimId === "string" && parsed.claimId.length > 0 ? { claimId: parsed.claimId } : {}),
      windowStartedAt: typeof parsed.windowStartedAt === "string" ? parsed.windowStartedAt : new Date().toISOString(),
      windowEndsAt: typeof parsed.windowEndsAt === "string" ? parsed.windowEndsAt : new Date(Date.now() + socialAlertWindowMs()).toISOString(),
      pushedSeverity: normalizeSocialSeverity(parsed.pushedSeverity),
    };
  } catch {
    return null;
  }
}

function mergeProviderOutcomes(
  existing: Record<string, unknown> | undefined,
  incoming: Record<string, unknown> | undefined,
): Record<string, unknown> | undefined {
  if (!existing && !incoming) return undefined;
  const merged = { ...(existing ?? {}), ...(incoming ?? {}) };
  return Object.keys(merged).length > 0 ? merged : undefined;
}

export interface RecordFlaggedSocialAlertInput {
  childId: string;
  familyId: string;
  sourceEventId?: string;
  flaggedDirection?: SocialDirection | null;
  childName?: string | null;
  deviceId?: string | null;
  appName: string;
  contact: string;
  /** The words of the message, only to recognise a repeat (ADR-0091). Never stored or logged. */
  text?: string;
  category: "social_concern" | "gaming_chat";
  severity: SocialSeverity;
  concernTypes: string[];
  /** Separate uncertain chats from the certain contact's alert window; scanning still proceeds. */
  contactUncertain?: boolean;
  /** #1575: boolean reported from raw Full SMS sender address, or null/undefined when absent. */
  senderIsService?: boolean | null;
  /** #1642: true when captured from a second app copy (Samsung Dual Messenger / Xiaomi Dual Apps). */
  secondCopy?: boolean;
  /** #1798: capture source (`screen`, `notification`, `sms`, `watch`, `video`, `browse`, ...). */
  source?: string;
  /** #1798: explicit override for content vs chat message wording. */
  contentKind?: SocialAlertContentKind;
  attribution?: Record<string, unknown>;
  /** When the message was written or read, for the parent. */
  message?: MessageTime;
  /** ADR-0096: see [mayBeOlder]. */
  maybeOlder?: boolean;
  now?: Date;
  /** Optional override for how long a concurrent replica polls `__pending__` before deferring via Redis. */
  pendingWaitMs?: number;
}

export interface RecordFlaggedSocialAlertResult {
  alertId: string | undefined;
  /** True when this message was absorbed into an open window without an immediate push. */
  throttled: boolean;
  /** True when a higher severity bypassed the open window and pushed immediately. */
  bypassed: boolean;
  /** True when CAS retries exhausted without committing; caller/sweep must retry and deferred entries stay queued. */
  retryable?: boolean;
  flaggedCount: number;
  throttleKey: string;
}

interface ApplyContext {
  familyId: string;
  childName?: string | null;
  appName: string;
  contact: string;
  contactKey: string;
  secondCopy?: boolean;
  source?: string;
  contentKind?: SocialAlertContentKind;
  throttleKey: string;
  nowMs: number;
  nowIso: string;
  windowEndsAtIso: string;
  redis: ReturnType<typeof getRedis>;
  /** #1061: push after every applied observation instead of waiting for the window summary. */
  pushEveryMessage?: boolean;
  /**
   * ADR-0096: the line is only shown. The alert may be days old, so its ten minutes and the person's places stay as they
   * are. [onlyUnread]: not when a parent reviewed the alert in the meantime.
   */
  shownOnly?: { onlyUnread: boolean };
}

async function applyObservationsToAlert(
  existing: Alert,
  state: SocialWindowRedisState | null,
  observations: DeferredSocialObservation[],
  ctx: ApplyContext,
): Promise<RecordFlaggedSocialAlertResult & { updatedAlert: Alert | null; committed: boolean }> {
  let current: Alert = existing;
  let updatedAlert: Alert | null = null;
  let bypass = false;
  let pushNow = false;
  let nextCount = existing.attemptCount ?? 1;
  let nextPushedSeverity: SocialSeverity = "warning";
  let effectiveWindowStart = ctx.nowIso;
  let effectiveWindowEnd = ctx.windowEndsAtIso;
  let latestObservedAt = ctx.nowIso;
  let restarted = false;
  // Asked at most once, also when the update has to be tried again.
  let place: Promise<boolean> | undefined;
  // ADR-0091 §1: all alerts with this name share the three places and the end of the ten minutes.
  const personKey = personNoticesKey({
    childId: existing.childId ?? "", appName: ctx.appName, secondCopy: ctx.secondCopy === true, contact: ctx.contact,
  }, getContactKeySalt());
  const person = ctx.shownOnly ? null : await readPersonNotices(ctx.redis, personKey, ctx.nowMs);
  let personChanged = false;
  let windowMoved = false;
  let noticesLeft = 0;
  const placeForNewPerson = () => (place ??= takeSocialPushBudget(ctx.redis, existing.childId ?? "", ctx.appName));

  for (let casAttempt = 0; casAttempt < 6; casAttempt += 1) {
    if (ctx.shownOnly?.onlyUnread && current.acknowledged) break;
    const existingMetaObj = (current.metadata && typeof current.metadata === "object" && !Array.isArray(current.metadata)
      ? current.metadata
      : {}) as Record<string, unknown>;
    const existingMeta = parseSocialWindowMetadata(existingMetaObj);
    const prevAppliedIds = Array.isArray(existingMetaObj.appliedDeferredIds)
      ? existingMetaObj.appliedDeferredIds.filter((x): x is string => typeof x === "string")
      : [];
    const appliedSet = new Set(prevAppliedIds);
    const batchSeen = new Set<string>();
    const unapplied: DeferredSocialObservation[] = [];
    for (const obs of observations) {
      if (obs.id) {
        if (appliedSet.has(obs.id) || batchSeen.has(obs.id)) continue;
        batchSeen.add(obs.id);
      }
      unapplied.push(obs);
    }

    const prevCount = existingMeta?.flaggedCount ?? current.attemptCount ?? 1;
    if (unapplied.length === 0) {
      return {
        alertId: current.id,
        throttled: true,
        bypassed: false,
        retryable: false,
        flaggedCount: prevCount,
        throttleKey: ctx.throttleKey,
        updatedAlert: current,
        committed: true,
      };
    }

    let highestIncomingSeverity: SocialSeverity = "info";
    latestObservedAt = ctx.nowIso;
    const allIncomingConcerns: string[] = [];
    let combinedAttribution: Record<string, unknown> | undefined;
    let latestSourceEventId = existingMeta?.latestSourceEventId;
    let latestSourceAt = existingMeta?.latestAt ?? "";
    // Missing or mixed direction remains unknown even as the window receives more scans.
    let flaggedDirection = normalizeSocialDirection(existingMetaObj.flaggedDirection);
    // #1575: missing or mixed service classification fails safe to null (never wrongly hides block/advice).
    let senderIsService = normalizeSenderIsService(existingMetaObj.senderIsService);
    for (const obs of unapplied) {
      if (flaggedDirection !== obs.flaggedDirection) flaggedDirection = null;
      if (senderIsService !== normalizeSenderIsService(obs.senderIsService)) senderIsService = null;
      if (SOCIAL_SEVERITY_RANK[obs.severity] > SOCIAL_SEVERITY_RANK[highestIncomingSeverity]) {
        highestIncomingSeverity = obs.severity;
      }
      if (obs.observedAt > latestObservedAt) {
        latestObservedAt = obs.observedAt;
      }
      if (obs.sourceEventId && (!latestSourceEventId || obs.observedAt >= latestSourceAt)) {
        latestSourceEventId = obs.sourceEventId;
        latestSourceAt = obs.observedAt;
      }
      allIncomingConcerns.push(...obs.concernTypes);
      combinedAttribution = mergeProviderOutcomes(combinedAttribution, obs.attribution);
    }
    const nextAppliedIds = [...prevAppliedIds, ...unapplied.map((o) => o.id).filter((x): x is string => Boolean(x))].slice(-100);
    nextCount = prevCount + unapplied.length;
    const prevPushedCount = existingMeta?.pushedCount ?? 1;
    const prevPushedSeverity =
      casAttempt === 0
        ? (existingMeta?.pushedSeverity ?? state?.pushedSeverity ?? normalizeSocialSeverity(current.severity))
        : (existingMeta?.pushedSeverity ?? normalizeSocialSeverity(current.severity));
    const nextSeverity =
      SOCIAL_SEVERITY_RANK[highestIncomingSeverity] > SOCIAL_SEVERITY_RANK[normalizeSocialSeverity(current.severity)]
        ? highestIncomingSeverity
        : normalizeSocialSeverity(current.severity);
    const pushEvery = ctx.pushEveryMessage === true;
    // ADR-0091 (#1430): up to three different messages of one person notify at once, a more serious one always. The
    // rest wait. A repeat of the same words neither notifies nor waits. `pushedCount` is the number of messages that
    // need no summary, so the summary counts exactly the waiting ones, wherever they stand.
    const allReviewed = reviewedCountOf(existingMetaObj, prevCount) === prevCount;
    let covered = allReviewed ? prevCount : prevPushedCount;
    let waitingIds = allReviewed ? [] : waitingSourceEventIds(existingMetaObj, prevCount, prevPushedCount);
    noticesLeft = person ? Math.max(0, NOTICES_PER_PERSON - person.used) : noticesLeftOf(existingMetaObj, prevPushedCount);
    personChanged = false;
    bypass = false;
    pushNow = false;
    restarted = false;
    nextPushedSeverity = prevPushedSeverity;
    const announced: Array<string | undefined> = [];
    for (const obs of unapplied) {
      const louder = obs.repeat === "louder" ||
        (obs.repeat === undefined && SOCIAL_SEVERITY_RANK[obs.severity] > SOCIAL_SEVERITY_RANK[nextPushedSeverity]);
      let notify = louder || pushEvery;
      if (!notify && obs.repeat === undefined && noticesLeft > 0) {
        // A card that only holds repeats has notified nobody yet: this is a new person for the parent (#1139).
        notify = noticesLeft < NOTICES_PER_PERSON || (await placeForNewPerson());
        if (!notify) {
          noticesLeft = 0;
          personChanged = true;
        }
      }
      if (notify) {
        personChanged = true;
        restarted ||= noticesLeft === NOTICES_PER_PERSON;
        noticesLeft = Math.max(0, noticesLeft - 1);
        pushNow = true;
        announced.push(obs.sourceEventId);
        bypass ||= louder;
        if (SOCIAL_SEVERITY_RANK[obs.severity] > SOCIAL_SEVERITY_RANK[nextPushedSeverity]) nextPushedSeverity = obs.severity;
      }
      if (notify || obs.repeat !== undefined) covered += 1;
      else waitingIds = waitingIds && obs.sourceEventId && waitingIds.length < MAX_GROUPED_SOURCE_EVENT_IDS
        ? [...waitingIds, obs.sourceEventId]
        : null;
    }
    const nextPushedCount = covered;
    const nextSummaryPending = nextCount > nextPushedCount;
    const mergedConcerns = keepMostSerious([...(existingMeta?.concernTypes ?? []), ...allIncomingConcerns], 5);
    const mergedAttribution = mergeProviderOutcomes(existingMeta?.providerOutcomes, combinedAttribution);
    // The ten minutes start with the first notification.
    effectiveWindowStart = restarted ? ctx.nowIso : existingMeta?.windowStartedAt ?? state?.windowStartedAt ?? ctx.nowIso;
    const ownWindowEnd = existingMeta?.windowEndsAt ?? state?.windowEndsAt;
    effectiveWindowEnd = person ? new Date(person.until).toISOString() : restarted ? ctx.windowEndsAtIso : ownWindowEnd ?? ctx.windowEndsAtIso;
    windowMoved = effectiveWindowEnd !== ownWindowEnd;
    const effectiveLatestAt =
      existingMeta?.latestAt && existingMeta.latestAt > latestObservedAt ? existingMeta.latestAt : latestObservedAt;
    const nextSourceEventIds = mergeSourceEventIds(
      existingMetaObj,
      unapplied.map((o) => o.sourceEventId),
    );
    // Exactly the lines the alert still names, so a long alert loses no mark and keeps none of a line that left it.
    const mayBeOlderIds = new Set<unknown>([
      ...(Array.isArray(existingMetaObj.maybeOlderEventIds) ? existingMetaObj.maybeOlderEventIds : []),
      ...unapplied.filter((o) => o.maybeOlder && o.sourceEventId).map((o) => o.sourceEventId),
    ]);
    const parsedActivityMs = Date.parse(effectiveLatestAt);
    const nextLastActivityAt = Number.isFinite(parsedActivityMs) ? new Date(parsedActivityMs) : new Date(ctx.nowMs);

    const resolvedSource = ctx.source ?? (typeof existingMetaObj.source === "string" ? existingMetaObj.source : undefined);
    const contentKind = socialAlertContentKind({
      appName: ctx.appName,
      source: resolvedSource,
      contentKind: existingMetaObj.contentKind ?? ctx.contentKind,
      videoId: existingMetaObj.videoId,
    });

    // #1139: a new delivery identity only when this update is pushed.
    const delivery = pushNow ? nextPushDelivery(existingMetaObj, ctx.nowIso) : undefined;
    const nextMetadata: Record<string, unknown> = {
      ...existingMetaObj,
      app: ctx.appName,
      contact: ctx.contact,
      contactKey: ctx.contactKey,
      contentKind,
      ...(resolvedSource ? { source: resolvedSource } : {}),
      concernTypes: mergedConcerns,
      flaggedCount: nextCount,
      flaggedDirection,
      ...(senderIsService !== null ? { senderIsService } : {}),
      latestAt: effectiveLatestAt,
      // A line that was perhaps read before is no newer message (ADR-0096).
      ...(ctx.shownOnly || !existingMetaObj.newestMessage ? {} : {
        newestMessage: newestMessageTime([parseMessageTime(existingMetaObj.newestMessage), ...unapplied.map((o) => o.message)]) ?? null,
      }),
      ...(latestSourceEventId ? { latestSourceEventId } : {}),
      ...(nextSourceEventIds.length > 0 ? { sourceEventIds: nextSourceEventIds } : {}),
      windowStartedAt: effectiveWindowStart,
      windowEndsAt: effectiveWindowEnd,
      pushedCount: nextPushedCount,
      pushedSeverity: nextPushedSeverity,
      noticesLeft,
      waitingSourceEventIds: waitingIds,
      summaryPending: nextSummaryPending,
      summaryPushed: existingMeta?.summaryPushed ?? false,
      bodyKey: "alertBodySocialConcern",
      bodyParams: {
        app: ctx.appName,
        ...(ctx.contact ? { contact: ctx.contact } : {}),
        ...(ctx.secondCopy ? { secondCopy: true } : {}),
      },
      ...(ctx.secondCopy ? { secondCopy: true } : {}),
      ...(nextAppliedIds.length > 0 ? { appliedDeferredIds: nextAppliedIds } : {}),
      ...(mergedAttribution ? { providerOutcomes: mergedAttribution } : {}),
      ...(ctx.shownOnly ? { maybeRepeatEventIds: maybeRepeatEventIds(existingMetaObj, unapplied.map((o) => o.sourceEventId)) } : {}),
      ...(mayBeOlderIds.size > 0 ? { maybeOlderEventIds: nextSourceEventIds.filter((id) => mayBeOlderIds.has(id)) } : {}),
      ...(delivery ? { ...delivery, ...addEventNotices(existingMetaObj, announced, delivery) } : {}),
    };
    if (senderIsService === null) {
      delete nextMetadata.senderIsService;
    }

    const displayApp = socialAlertDisplayApp(ctx.appName, ctx.secondCopy === true);
    const nextBody = formatSocialAlertBody({
      count: nextCount,
      displayApp,
      contact: ctx.contact,
      contentKind,
      isInitial: false,
    });
    const casData = {
      severity: nextSeverity,
      attemptCount: nextCount,
      body: nextBody,
      acknowledged: false,
      lastActivityAt: nextLastActivityAt,
      metadata: nextMetadata as Prisma.InputJsonValue,
    };
    const casRes = await prisma.alert.updateMany({
      where: {
        id: current.id,
        attemptCount: prevCount,
        acknowledged: current.acknowledged,
        ...(existingMetaObj === current.metadata
          ? { metadata: { equals: existingMetaObj as Prisma.InputJsonValue } }
          : {}),
      },
      data: casData,
    });
    if (casRes && typeof casRes.count === "number") {
      if (casRes.count === 1) {
        updatedAlert = (await prisma.alert.findUnique({ where: { id: current.id } })) ?? {
          ...current,
          ...casData,
          metadata: nextMetadata as Prisma.JsonValue,
        };
        break;
      }
      const refreshed = await prisma.alert.findUnique({ where: { id: current.id } });
      if (!refreshed) break;
      current = refreshed;
      continue;
    }

    const updated = await prisma.alert.update({ where: { id: current.id }, data: casData });
    updatedAlert = updated ?? {
      ...current,
      ...casData,
      metadata: nextMetadata as Prisma.JsonValue,
    };
    break;
  }

  if (!updatedAlert) {
    // All CAS attempts conflicted: do NOT acknowledge deferred entries; return an explicit retryable outcome.
    return {
      alertId: current.id,
      throttled: true,
      bypassed: false,
      retryable: true,
      flaggedCount: current.attemptCount ?? 1,
      throttleKey: ctx.throttleKey,
      updatedAlert: null,
      committed: false,
    };
  }

  if (personChanged) {
    await writePersonNotices(ctx.redis, personKey, {
      used: NOTICES_PER_PERSON - noticesLeft,
      until: person?.until ?? Date.parse(effectiveWindowEnd),
      rank: Math.max(person?.rank ?? 0, SOCIAL_SEVERITY_RANK[nextPushedSeverity]),
    }, ctx.nowMs);
  }
  await publishFamilyEvent(ctx.familyId, { type: "alert", payload: updatedAlert, ts: latestObservedAt });

  if (bypass || windowMoved) {
    const remainingSeconds = Math.max(1, Math.ceil((Date.parse(effectiveWindowEnd) - ctx.nowMs) / 1000));
    const updatedMeta = parseSocialWindowMetadata(updatedAlert.metadata);
    const nextRedisState: SocialWindowRedisState = {
      alertId: updatedAlert.id,
      ...(updatedMeta?.windowClaimId ? { claimId: updatedMeta.windowClaimId } : state?.claimId ? { claimId: state.claimId } : {}),
      windowStartedAt: effectiveWindowStart,
      windowEndsAt: effectiveWindowEnd,
      pushedSeverity: nextPushedSeverity,
    };
    await ctx.redis
      .set(
        ctx.throttleKey,
        JSON.stringify(nextRedisState),
        "EX",
        Number.isFinite(remainingSeconds) ? remainingSeconds : socialAlertWindowSeconds(),
      )
      .catch(() => undefined);
  }
  if (pushNow) {
    await notifyParentsOfAlert(ctx.familyId, updatedAlert, ctx.childName ?? undefined);
  }

  return {
    alertId: updatedAlert.id,
    throttled: !pushNow,
    bypassed: bypass,
    retryable: false,
    flaggedCount: nextCount,
    throttleKey: ctx.throttleKey,
    updatedAlert,
    committed: true,
  };
}

/**
 * Idempotently replay any deferred observations still in `${throttleKey}:deferred` onto `alert`,
 * trimming them from Redis **only after** the database update commits (#1029).
 */
export async function replayDeferredSocialObservations(
  alert: Alert,
  opts: { familyId: string; childName?: string | null; now?: Date },
): Promise<Alert> {
  const meta = parseSocialWindowMetadata(alert.metadata);
  if (!meta?.contactKey || !meta.windowClaimId) return alert;
  const redis = getRedis();
  const throttleKey = `social:alert:${alert.childId}:${meta.app.trim().toLowerCase()}:${meta.contactKey}`;
  const deferredKey = socialAlertDeferredKey(throttleKey, meta.windowClaimId);
  const { rawCount, observations } = await peekDeferredEntries(redis, deferredKey);
  if (rawCount === 0) return alert;
  const matching = observations.filter((o) => !o.claimId || o.claimId === meta.windowClaimId);
  if (matching.length === 0) {
    if (observations.length === 0) {
      await ackDeferredEntries(redis, deferredKey, rawCount);
    }
    return alert;
  }
  const now = opts.now ?? new Date();
  const result = await applyObservationsToAlert(alert, null, matching, {
    familyId: opts.familyId,
    childName: opts.childName,
    appName: meta.app,
    contact: meta.contact,
    contactKey: meta.contactKey,
    secondCopy: meta.secondCopy === true,
    ...(meta.source ? { source: meta.source } : {}),
    ...(meta.contentKind ? { contentKind: meta.contentKind } : {}),
    throttleKey,
    nowMs: now.getTime(),
    nowIso: now.toISOString(),
    windowEndsAtIso: meta.windowEndsAt,
    redis,
  });
  if (result.committed) {
    await ackDeferredEntries(redis, deferredKey, rawCount);
  }
  return result.updatedAlert ?? alert;
}

/** The lines of an alert that may be a message it already has (ADR-0096). IDs only, the last 25. */
function maybeRepeatEventIds(metadata: Record<string, unknown>, added: Array<string | undefined> = []): string[] {
  const before = Array.isArray(metadata.maybeRepeatEventIds) ? metadata.maybeRepeatEventIds : [];
  return [...new Set([...before, ...added])]
    .filter((id): id is string => typeof id === "string" && id.length > 0)
    .slice(-MAX_GROUPED_SOURCE_EVENT_IDS);
}

/** A line that arrived this long before it was read counts as new. The Parent app names both times from here on, too. */
const NEW_LINE_MS = 10 * 60_000;

/**
 * ADR-0096: the parent sees when the phone read this message, but it may have been written much earlier: a line of an open
 * chat without a time of its own. Not when the phone knows that the line arrived just before. Only WhatsApp's chat says
 * that ([countsItsLines]); from another app the number is ignored. `maybeOlderEventIds` in the alert names these lines.
 */
export function mayBeOlder(line: {
  appName: string;
  source?: string;
  capturedAt?: Date | null;
  writtenAt?: Date | null;
  capturedAgoMs?: number | null;
  maybeReadWithinMs?: number | null;
}): boolean {
  if (line.source !== "screen" || !line.capturedAt || line.writtenAt) return false;
  if (!countsItsLines(line.appName) || typeof line.maybeReadWithinMs !== "number") return true;
  // Both count from now, so their difference is the longest the line can have stood there when it was read.
  return line.maybeReadWithinMs - (line.capturedAgoMs ?? 0) > NEW_LINE_MS;
}

/** ADR-0096: how long a message that is read again counts as "may be the same one". Karim's choice of 26 December 2026. */
export const LATE_READ_MS = 48 * 60 * 60_000;

/** Two uploads take different time to arrive, so the times worked out from them can be a little apart. */
const LATE_READ_SLACK_MS = 60_000;

/** Only WhatsApp's open chat says how many lines it has, so there the phone itself marks a line that may be old. */
export const countsItsLines = (appName: string) => appName.trim().toLowerCase() === "whatsapp";

/** Not a name: a placeholder for a hidden number or address, a word for "nobody known", the app's own name. */
const NOT_A_NAME = /\[[a-z]+\]|^unknown(?: (?:contact|sender|number|user))?$/i;
const literalName = (contact: string) => contact.normalize("NFC").trim();
export function isRealName(contact: string, appName: string): boolean {
  const name = literalName(contact);
  return /[\p{L}\p{N}]/u.test(name) && !NOT_A_NAME.test(name) && name.toLowerCase() !== appName.trim().toLowerCase();
}

export interface LateReadInput {
  childId: string;
  familyId: string;
  sourceEventId: string;
  childName?: string | null;
  appName: string;
  contact: string;
  secondCopy?: boolean;
  /** `templateHash` of the words. */
  templateHash: string;
  /** When the phone read this line, if it said so. */
  capturedAt?: Date | null;
  /** The line is at most this old. */
  maybeReadWithinMs?: number;
  /**
   * §8, for an app that can't say whether a line is old: the line may use, once, a message that a notification of this
   * phone told. [writtenAt] is the line's own time, when the app gave one.
   */
  usesNoticeOf?: { deviceId: string; writtenAt: Date | null };
  flaggedDirection?: SocialDirection | null;
  severity: SocialSeverity;
  concernTypes: string[];
  attribution?: Record<string, unknown>;
  /** See [mayBeOlder]. */
  maybeOlder?: boolean;
  now?: Date;
}

/**
 * ADR-0096 (#1430): the phone may have read this line of an open chat before. It goes into the alert that has the first one, unread and without a notification. The phone's word is not enough: the server looks for
 * the first message and its alert itself. Returns false when it doesn't find them, when this read is more
 * serious, or when it is critical and a parent has reviewed that alert. Then the message notifies like any other.
 */
export async function showLateRead(input: LateReadInput): Promise<boolean> {
  const now = input.now ?? new Date();
  const name = cleanName(input.contact);
  if (!name || !input.templateHash) return false;
  const notice = input.usesNoticeOf;
  if (!notice && input.maybeReadWithinMs === undefined) return false;
  // The child's own line is not a second reading of a message from somebody else (Codex, Ahmed on #2549).
  if (notice && (!isRealName(input.contact, input.appName) || normalizeSocialDirection(input.flaggedDirection) === "outbound")) return false;
  const readAt = input.capturedAt?.getTime() ?? now.getTime();
  const oldest = notice ? readAt - LATE_READ_MS
    : Math.max(readAt - LATE_READ_MS, now.getTime() - input.maybeReadWithinMs! - LATE_READ_SLACK_MS);
  // A message is stored after it is read, so this finds every candidate. What counts is when it was read: a message that
  // waited on the phone is older than its row.
  const events = await prisma.socialEvent.findMany({
    where: {
      childId: input.childId,
      app: input.appName,
      templateHash: input.templateHash,
      id: { not: input.sourceEventId },
      createdAt: { gte: new Date(oldest) },
      ...(notice ? { noticeDeviceId: notice.deviceId, OR: [{ noticeUsedById: null }, { noticeUsedById: input.sourceEventId }] } : {}),
    },
    select: { id: true, contact: true, severity: true, direction: true, createdAt: true, capturedAt: true, writtenAt: true },
    orderBy: { createdAt: "desc" },
    take: 25,
  });
  for (const event of events) {
    if ((event.capturedAt ?? event.createdAt).getTime() < oldest) continue;
    // Both times are known, and the other message was read later than this one: it can't be the one read before.
    if (input.capturedAt && event.capturedAt && event.capturedAt.getTime() > readAt + LATE_READ_SLACK_MS) continue;
    if (cleanName(event.contact) !== name) continue;
    if (notice) {
      if (literalName(event.contact) !== literalName(input.contact)) continue;
      // Written after the first one was written, or after it was read: a new message.
      const lineAt = notice.writtenAt?.getTime();
      if (lineAt !== undefined && (event.writtenAt ? lineAt > event.writtenAt.getTime()
        : lineAt > (event.capturedAt ?? event.createdAt).getTime() + LATE_READ_SLACK_MS)) continue;
    }
    // The name is the chat's, so both sides have the same one. The child's own words are not the contact's message.
    const [writer, before] = [normalizeSocialDirection(input.flaggedDirection), normalizeSocialDirection(event.direction)];
    if (writer && before && writer !== before) continue;
    if (SOCIAL_SEVERITY_RANK[input.severity] > SOCIAL_SEVERITY_RANK[normalizeSocialSeverity(event.severity)]) continue;
    // The column holds UTC without a zone, so the bound is turned into the same, whatever zone the session is in.
    const [alert] = await prisma.$queryRaw<Alert[]>`
      SELECT * FROM "Alert"
      WHERE "childId" = ${input.childId} AND "lastActivityAt" >= ${new Date(event.createdAt.getTime() - LATE_READ_SLACK_MS)}::timestamptz AT TIME ZONE 'UTC'
        AND "category" IN ('social_concern', 'gaming_chat') AND NOT "heldDuringSetup"
        AND "metadata"->'sourceEventIds' @> ${JSON.stringify([event.id])}::jsonb
      ORDER BY "createdAt" DESC LIMIT 1`;
    const metadata = (alert?.metadata ?? {}) as Record<string, unknown>;
    const window = parseSocialWindowMetadata(metadata);
    if (!alert || !window || (window.secondCopy === true) !== (input.secondCopy === true)) continue;
    // A line that was itself only shown told nobody.
    if (maybeRepeatEventIds(metadata).includes(event.id)) continue;
    const onlyUnread = input.severity === "critical";
    const throttleKey = `social:alert:${input.childId}:${window.app.trim().toLowerCase()}:${window.contactKey}`;
    // One step in the database, so two lines that arrive together can't both use it.
    if (notice && !(await useNotice(event.id, notice.deviceId, input.sourceEventId))) continue;
    const show = () => withThrottleKeyLock(throttleKey, () => applyObservationsToAlert(alert, null, [{
      id: input.sourceEventId,
      sourceEventId: input.sourceEventId,
      severity: input.severity,
      concernTypes: input.concernTypes,
      observedAt: now.toISOString(),
      flaggedDirection: normalizeSocialDirection(input.flaggedDirection),
      ...(input.attribution && Object.keys(input.attribution).length > 0 ? { attribution: input.attribution } : {}),
      repeat: "same",
      ...(input.maybeOlder ? { maybeOlder: true } : {}),
    }], {
      familyId: input.familyId,
      childName: input.childName,
      appName: window.app,
      contact: window.contact,
      contactKey: window.contactKey,
      secondCopy: window.secondCopy === true,
      ...(window.source ? { source: window.source } : {}),
      ...(window.contentKind ? { contentKind: window.contentKind } : {}),
      throttleKey,
      nowMs: now.getTime(),
      nowIso: now.toISOString(),
      windowEndsAtIso: window.windowEndsAt,
      redis: getRedis(),
      shownOnly: { onlyUnread },
    }));
    if (!notice) return (await show()).committed;
    let shown = false;
    try {
      shown = (await show()).committed;
    } finally {
      if (!shown) await giveNoticeBack(event.id, input.sourceEventId);
    }
    return shown;
  }
  return false;
}

async function useNotice(eventId: string, deviceId: string, lineId: string): Promise<boolean> {
  const { count } = await prisma.socialEvent.updateMany({
    where: { id: eventId, noticeDeviceId: deviceId, OR: [{ noticeUsedById: null }, { noticeUsedById: lineId }] },
    data: { noticeUsedById: lineId },
  });
  return count === 1;
}

async function giveNoticeBack(eventId: string, lineId: string): Promise<void> {
  await prisma.socialEvent.updateMany({ where: { id: eventId, noticeUsedById: lineId }, data: { noticeUsedById: null } });
}

/**
 * Record a flagged social scan against its per-contact 10-minute alert window (#1029).
 *
 * - First flagged message in the window: creates one `Alert` row (`flaggedCount = 1`, `pushedCount = 1`),
 *   publishes it to the live family feed, and pushes parents immediately.
 * - Subsequent flagged messages in the same contact's window: updates the same `Alert` row in place
 *   (`flaggedCount` + `attemptCount` increment, `latestAt` updates, `concernTypes` merge, `acknowledged`
 *   resets to `false`, realtime event publishes to move the card to top). The second and third different
 *   message of a person push at once, later ones wait; the same words again do neither (ADR-0091).
 * - Multi-replica cold start: if replica 2 arrives while replica 1's initial insert is still in flight
 *   (`__pending__`), replica 2 waits with backoff up to `pendingWaitMs` and, if still pending, atomically
 *   hands off its observation to `${throttleKey}:deferred` via Lua so replica 1 folds it immediately on
 *   publish — zero lost increments regardless of insert latency.
 * - Severity bypass: if `severity` strictly exceeds `pushedSeverity`, pushes parents immediately, also
 *   after the third. Messages that wait stay waiting: `pushedCount` counts only what needs no summary.
 * - Window close: if `flaggedCount > pushedCount` when `windowEndsAt` passes, `runSocialAlertSummarySweep`
 *   sends one summary push and starts a fresh 10-minute window.
 */
export async function recordFlaggedSocialAlert(
  input: RecordFlaggedSocialAlertInput,
): Promise<RecordFlaggedSocialAlertResult> {
  const { childId, familyId, sourceEventId, childName, deviceId, appName, category, severity, concernTypes, attribution } = input;
  const contact = input.contact.trim();
  const flaggedDirection = normalizeSocialDirection(input.flaggedDirection);
  const senderIsService = normalizeSenderIsService(input.senderIsService);
  const secondCopy = input.secondCopy === true;
  const contactKey = socialContactKey(childId, contact, process.env, input.contactUncertain === true, secondCopy);
  const throttleKey = socialAlertThrottleKey(childId, appName, contact, process.env, input.contactUncertain === true, secondCopy);
  const personKey = personNoticesKey({ childId, appName, secondCopy, contact }, getContactKeySalt());
  const pushEvery = pushEveryMessageEnabled();
  const waitBudgetMs =
    typeof input.pendingWaitMs === "number" && Number.isFinite(input.pendingWaitMs) && input.pendingWaitMs >= 0
      ? input.pendingWaitMs
      : DEFAULT_PENDING_WAIT_MS;

  const record = async (repeat?: "same" | "louder"): Promise<RecordFlaggedSocialAlertResult> =>
    withThrottleKeyLock(personKey ?? throttleKey, async () => {
    const now = input.now ?? new Date();
    const nowMs = now.getTime();
    const nowIso = now.toISOString();
    const windowEndsAtIso = new Date(nowMs + socialAlertWindowMs()).toISOString();
    const redis = getRedis();
    const observation: DeferredSocialObservation = {
      // The event's own ID, so a repeat after a crash finds that this alert counts it already (#1603).
      id: sourceEventId ?? randomUUID(),
      severity,
      concernTypes,
      observedAt: nowIso,
      flaggedDirection,
      senderIsService,
      ...(sourceEventId ? { sourceEventId } : {}),
      ...(input.message ? { message: input.message } : {}),
      ...(attribution && Object.keys(attribution).length > 0 ? { attribution } : {}),
      ...(repeat ? { repeat } : {}),
      ...(input.maybeOlder ? { maybeOlder: true } : {}),
    };
    const contentKind = socialAlertContentKind({
      appName,
      source: input.source,
      contentKind: input.contentKind,
    });
    const applyCtx: ApplyContext = {
      familyId,
      childName,
      appName,
      contact,
      contactKey,
      secondCopy,
      ...(input.source ? { source: input.source } : {}),
      contentKind,
      throttleKey,
      nowMs,
      nowIso,
      windowEndsAtIso,
      redis,
      pushEveryMessage: pushEvery,
    };

    for (let claimPass = 0; claimPass < 2; claimPass += 1) {
      const claimId = randomUUID();
      const pendingToken = `${PENDING_PREFIX}${claimId}`;
      const claimed = (await redis.set(throttleKey, pendingToken, "EX", socialAlertWindowSeconds(), "NX")) === "OK";
      if (claimed) {
        // #1139 + #1430: only opening a NEW contact window consumes a (child, app) first-N push
        // budget slot (a critical first line or explicit pushEvery switch always pushes without
        // taking a slot). Later messages of the same person never take one.
        // A repeat under another name (ADR-0091) opens the person's own card, tells nobody and takes no place.
        // A name the parent was told about in these ten minutes is no new person, also when this alert is new: it goes on
        // with the places that are left and ends with the same ten minutes. A higher level than before always notifies.
        const silentRepeat = repeat === "same" && !pushEvery;
        const person = await readPersonNotices(redis, personKey, nowMs);
        const always = severity === "critical" || repeat === "louder" || pushEvery ||
          (person !== null && SOCIAL_SEVERITY_RANK[severity] > person.rank);
        const budgetAllowed = !silentRepeat &&
          (always || (person ? person.used < NOTICES_PER_PERSON : await takeSocialPushBudget(redis, childId, appName)));
        const waits = !budgetAllowed && !silentRepeat;
        const used = budgetAllowed ? Math.min(NOTICES_PER_PERSON, (person?.used ?? 0) + 1) : waits ? NOTICES_PER_PERSON : person?.used ?? 0;
        const endsAtMs = person?.until ?? nowMs + socialAlertWindowMs();
        const endsAtIso = new Date(endsAtMs).toISOString();
        const windowSeconds = Math.max(1, Math.ceil((endsAtMs - nowMs) / 1000));
        const ownDeferredKey = socialAlertDeferredKey(throttleKey, claimId);
        const delivery = budgetAllowed ? nextPushDelivery(null, nowIso) : undefined;
        let alert: Alert | undefined;
        try {
          // Alerts never carry the message snippet; metadata holds app/contact/concernTypes and
          // #1029 per-contact window counters. Push payloads never carry text or contact names (#410, #1029).
          const displayApp = socialAlertDisplayApp(appName, secondCopy);
          alert = await raiseAlert({
            childId,
            familyId,
            deviceId,
            severity,
            category,
            title: `Social concern in ${displayApp}`,
            body: formatSocialAlertBody({ count: 1, displayApp, contact, contentKind, isInitial: true }),
            bodyKey: "alertBodySocialConcern",
            params: { app: appName, ...(contact ? { contact } : {}), ...(secondCopy ? { secondCopy: true } : {}) },
            attemptCount: 1,
            metadata: {
              app: appName,
              contact,
              contactKey,
              contentKind,
              ...(input.source ? { source: input.source } : {}),
              ...(input.contactUncertain === true && { contactUncertain: true }),
              ...(senderIsService !== null && { senderIsService }),
              ...(secondCopy && { secondCopy: true }),
              windowClaimId: claimId,
              concernTypes,
              flaggedCount: 1,
              flaggedDirection,
              latestAt: nowIso,
              ...(input.message ? { newestMessage: input.message } : {}),
              ...(input.maybeOlder && sourceEventId ? { maybeOlderEventIds: [sourceEventId] } : {}),
              // The alert link stays on its original event while feedback follows the latest event;
              // #1349 also keeps the authoritative list of grouped event IDs for compact detail display.
              ...(sourceEventId
                ? {
                    primarySocialEventId: sourceEventId,
                    latestSourceEventId: sourceEventId,
                    sourceEventIds: [sourceEventId],
                  }
                : {}),
              windowStartedAt: nowIso,
              windowEndsAt: endsAtIso,
              // #1139: past the (child, app) budget a new card is written and published but not pushed;
              // the window summary carries it.
              pushedCount: waits ? 0 : 1,
              pushedSeverity: severity,
              noticesLeft: NOTICES_PER_PERSON - used,
              waitingSourceEventIds: waits ? (sourceEventId ? [sourceEventId] : null) : [],
              summaryPending: waits,
              summaryPushed: false,
              ...(delivery ? { ...delivery, ...addEventNotices(null, [sourceEventId], delivery) } : { pushDeliverySeq: 0 }),
              ...(attribution && Object.keys(attribution).length > 0 && { providerOutcomes: attribution }),
            },
            childName: childName ?? undefined,
            skipPush: !budgetAllowed,
          });
        } catch (err) {
          const released = await redis
            .eval(SOCIAL_PENDING_RELEASE_SCRIPT, 1, throttleKey, pendingToken)
            .catch(() => null);
          if (released !== 0 && released !== 1) {
            await redis.del(throttleKey).catch(() => undefined);
          }
          throw err;
        }

        if (alert?.id) {
          if (!silentRepeat) {
            await writePersonNotices(redis, personKey, {
              used, until: endsAtMs, rank: Math.max(person?.rank ?? 0, SOCIAL_SEVERITY_RANK[severity]),
            }, nowMs);
          }
          const state: SocialWindowRedisState = {
            alertId: alert.id,
            claimId,
            windowStartedAt: nowIso,
            windowEndsAt: endsAtIso,
            pushedSeverity: severity,
          };
          const payload = JSON.stringify(state);
          const peekedRaw = await redis
            .eval(
              SOCIAL_PENDING_PUBLISH_AND_PEEK_SCRIPT,
              2,
              throttleKey,
              ownDeferredKey,
              payload,
              String(windowSeconds),
            )
            .catch(() => null);
          let deferred: DeferredSocialObservation[] = [];
          let peekedRawCount = 0;
          if (Array.isArray(peekedRaw)) {
            peekedRawCount = peekedRaw.length;
            deferred = peekedRaw
              .map(parseDeferredObservation)
              .filter((x): x is DeferredSocialObservation => x !== null && (!x.claimId || x.claimId === claimId));
          } else {
            await redis.set(throttleKey, payload, "EX", windowSeconds).catch(() => undefined);
          }

          if (deferred.length > 0) {
            const folded = await applyObservationsToAlert(alert, state, deferred, applyCtx);
            // Acknowledge ONLY after DB commit or confirmed idempotent replay (Codex 7119141081).
            if (folded.committed) {
              await ackDeferredEntries(redis, ownDeferredKey, peekedRawCount);
            }
            return {
              alertId: folded.alertId,
              throttled: false,
              bypassed: folded.bypassed,
              ...(folded.retryable ? { retryable: true } : {}),
              flaggedCount: folded.flaggedCount,
              throttleKey,
            };
          } else if (peekedRawCount > 0) {
            await ackDeferredEntries(redis, ownDeferredKey, peekedRawCount);
          }
        }
        return { alertId: alert?.id, throttled: !budgetAllowed, bypassed: false, flaggedCount: 1, throttleKey };
      }

      // Window already open (or initial insert still in flight on another replica).
      let raw = await redis.get(throttleKey).catch(() => null);
      let state = parseRedisWindowState(raw);
      let shouldRetryClaim = false;

      if (parsePendingClaimId(raw) !== null) {
        let waitedMs = 0;
        let stepIdx = 0;
        while (parsePendingClaimId(raw) !== null && waitedMs < waitBudgetMs) {
          const delay = Math.min(
            PENDING_BACKOFF_STEPS_MS[Math.min(stepIdx, PENDING_BACKOFF_STEPS_MS.length - 1)]!,
            waitBudgetMs - waitedMs,
          );
          stepIdx += 1;
          await new Promise((resolve) => setTimeout(resolve, delay));
          waitedMs += delay;
          raw = await redis.get(throttleKey).catch(() => null);
          if (raw === null) {
            shouldRetryClaim = true;
            break;
          }
          if (parsePendingClaimId(raw) === null) {
            state = parseRedisWindowState(raw);
            break;
          }
        }

        if (shouldRetryClaim && claimPass === 0) {
          continue;
        }

        // Still pending after wait budget: bind handoff strictly to the active claimId's queue.
        const targetClaimId = parsePendingClaimId(raw);
        if (targetClaimId !== null && raw !== null) {
          const targetDeferredKey = socialAlertDeferredKey(throttleKey, targetClaimId);
          const boundObservation: DeferredSocialObservation = { ...observation, claimId: targetClaimId };
          const deferRes = await redis
            .eval(
              SOCIAL_PENDING_DEFER_SCRIPT,
              2,
              throttleKey,
              targetDeferredKey,
              raw,
              JSON.stringify(boundObservation),
              String(socialAlertWindowSeconds()),
            )
            .catch(() => null);
          if (deferRes === "DEFERRED") {
            return { alertId: undefined, throttled: true, bypassed: false, flaggedCount: 1, throttleKey };
          }
          if (deferRes === "" && claimPass === 0) {
            continue;
          }
          if (typeof deferRes === "string" && deferRes.length > 0) {
            if (parsePendingClaimId(deferRes) !== null && claimPass === 0) {
              continue;
            }
            state = parseRedisWindowState(deferRes);
          }
        }
      }

      let existing: Alert | null = null;
      if (state?.alertId) {
        existing = await prisma.alert.findUnique({ where: { id: state.alertId } });
      }
      if (!existing) {
        const recent = await prisma.alert.findMany({
          where: {
            childId,
            category,
            createdAt: { gte: new Date(nowMs - socialAlertWindowMs()) },
          },
          orderBy: { createdAt: "desc" },
          take: 25,
        });
        if (Array.isArray(recent)) {
          existing = recent.find((row) => {
            const parsed = parseSocialWindowMetadata(row.metadata);
            return parsed?.contactKey === contactKey && parsed.app.toLowerCase() === appName.trim().toLowerCase();
          }) ?? null;
        }
      }

      if (!existing) {
        return { alertId: state?.alertId, throttled: true, bypassed: false, flaggedCount: 1, throttleKey };
      }

      const existingMeta = parseSocialWindowMetadata(existing.metadata);
      const existingClaimId = existingMeta?.windowClaimId ?? state?.claimId;
      const windowDeferredKey = existingClaimId ? socialAlertDeferredKey(throttleKey, existingClaimId) : null;
      const pending = windowDeferredKey
        ? await peekDeferredEntries(redis, windowDeferredKey)
        : { rawCount: 0, observations: [] };
      const matchingPending = existingClaimId
        ? pending.observations.filter((o) => !o.claimId || o.claimId === existingClaimId)
        : [];
      const batch = matchingPending.length > 0 ? [...matchingPending, observation] : [observation];
      const applied = await applyObservationsToAlert(existing, state, batch, applyCtx);
      // #1139: applyObservationsToAlert pushes by itself (budget slot, critical, step-up, or the #1061 switch).
      if (applied.committed && windowDeferredKey && pending.rawCount > 0) {
        await ackDeferredEntries(redis, windowDeferredKey, pending.rawCount);
      }
      return {
        alertId: applied.alertId,
        throttled: applied.throttled,
        bypassed: applied.bypassed,
        ...(applied.retryable ? { retryable: true } : {}),
        flaggedCount: applied.flaggedCount,
        throttleKey: applied.throttleKey,
      };
    }

    return { alertId: undefined, throttled: true, bypassed: false, retryable: true, flaggedCount: 1, throttleKey };
  });

  const read = input.text ? toldMessageKeys({ childId, appName, secondCopy, text: input.text, contact }, getContactKeySalt()) : null;
  if (!read) return record();
  // One read of the same words after the other, also when one upload holds the same message twice.
  return withThrottleKeyLock(read.key, async () => {
    const redis = getRedis();
    const nowMs = (input.now ?? new Date()).getTime();
    const windowMs = socialAlertWindowMs();
    const told = await readToldMessages(redis, read.key, nowMs, windowMs);
    const earlier = findRepeated(told, read.nameKey);
    const rank = SOCIAL_SEVERITY_RANK[severity];
    const repeat = earlier ? (rank > earlier.rank ? "louder" : "same") : undefined;
    // A read without a name belongs on the card that has the message already, not on a card of its own.
    const onto = earlier && (earlier.contactKey === contactKey || read.nameKey === "")
      ? await prisma.alert.findUnique({ where: { id: earlier.alertId } })
      : null;
    const result = (onto && repeat && await addRepeat(onto, repeat)) || await record(repeat);
    if (result.alertId && !result.retryable && repeat !== "same") {
      const entry: ToldMessage = {
        alertId: result.alertId,
        contactKey: onto && earlier && result.alertId === earlier.alertId ? earlier.contactKey : contactKey,
        nameKey: read.nameKey || earlier?.nameKey || "",
        rank,
        at: nowMs,
      };
      await writeToldMessages(redis, read.key, [...told.filter((other) => other !== earlier), entry], windowMs);
    } else if (result.alertId && !result.retryable && earlier && earlier.nameKey === "" && read.nameKey !== "") {
      // The read without a name now has one: the next name with the same words is a new message.
      const named = { ...earlier, alertId: result.alertId, contactKey, nameKey: read.nameKey };
      await writeToldMessages(redis, read.key, told.map((other) => (other === earlier ? named : other)), windowMs);
    }
    return result;
  });

  async function addRepeat(alert: Alert, repeat: "same" | "louder"): Promise<RecordFlaggedSocialAlertResult | null> {
    const meta = parseSocialWindowMetadata(alert.metadata);
    if (!meta?.contactKey) return null;
    const now = input.now ?? new Date();
    const cardPerson = { childId, appName: meta.app, secondCopy: meta.secondCopy === true, contact: meta.contact };
    const cardKey = `social:alert:${childId}:${meta.app.trim().toLowerCase()}:${meta.contactKey}`;
    const applied = await withThrottleKeyLock(personNoticesKey(cardPerson, getContactKeySalt()) ?? cardKey, () => applyObservationsToAlert(alert, null, [{
      // Like every observation: a repeat after a crash finds it here (#1603).
      id: sourceEventId ?? randomUUID(),
      severity,
      concernTypes,
      observedAt: now.toISOString(),
      flaggedDirection,
      repeat,
      ...(sourceEventId ? { sourceEventId } : {}),
      ...(input.message ? { message: input.message } : {}),
      ...(attribution && Object.keys(attribution).length > 0 ? { attribution } : {}),
    }], {
      familyId,
      childName,
      appName: meta.app,
      contact: meta.contact,
      contactKey: meta.contactKey,
      secondCopy: meta.secondCopy === true,
      ...(meta.source ? { source: meta.source } : {}),
      ...(meta.contentKind ? { contentKind: meta.contentKind } : {}),
      throttleKey: cardKey,
      nowMs: now.getTime(),
      nowIso: now.toISOString(),
      windowEndsAtIso: new Date(now.getTime() + socialAlertWindowMs()).toISOString(),
      redis: getRedis(),
      pushEveryMessage: pushEvery,
    }));
    if (!applied.committed) return null;
    const { updatedAlert: _alert, committed: _committed, ...result } = applied;
    return result;
  }
}
