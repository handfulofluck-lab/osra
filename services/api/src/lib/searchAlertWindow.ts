import type { Alert, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { storeAlertOnce } from "./alerts.js";
import { notifyParentsOfAlert } from "./push/notify.js";
import { addEventNotices, newestMessageTime, parseMessageTime, type MessageTime } from "./socialAlertWindow.js";

/** #1517: 5-minute alert throttle & aggregation window per (child, engine). */
export const SEARCH_ALERT_THROTTLE_SECONDS = 300;
export const SEARCH_ALERT_THROTTLE_MS = SEARCH_ALERT_THROTTLE_SECONDS * 1000;

/** Bounded cap on linked SocialEvent IDs persisted on one search Alert metadata row. */
export const MAX_GROUPED_SEARCH_EVENT_IDS = 25;

/** Legacy sentinel an older build held in Redis while it created the initial Alert row. */
const SEARCH_ALERT_PENDING_SENTINEL = "__pending__";

/** Per-(child, engine) grouping transaction: up to 30 s to start and 60 s to finish one create-or-merge. */
const SEARCH_ALERT_LOCK_WAIT_MS = 30_000;
const SEARCH_ALERT_LOCK_TTL_MS = 60_000;

export type SearchSeverity = "info" | "warning" | "critical";

const SEVERITY_RANK: Record<SearchSeverity, number> = { info: 0, warning: 1, critical: 2 };

function normalizeSeverity(value: unknown): SearchSeverity {
  return value === "info" || value === "warning" || value === "critical" ? value : "warning";
}

function asMetaObject(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

export function searchAlertThrottleKey(childId: string, engine: string): string {
  return `content:search-alert:${childId}:${engine.trim().toLowerCase()}`;
}

/**
 * Merge opaque SocialEvent IDs linked to a search alert, preserving `primarySocialEventId` at
 * index 0 and keeping the newest remaining IDs within [MAX_GROUPED_SEARCH_EVENT_IDS].
 */
export function mergeSearchSourceEventIds(
  existingMeta: Record<string, unknown>,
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
  if (Array.isArray(existingMeta.sourceEventIds)) {
    for (const id of existingMeta.sourceEventIds) pushId(id);
  }
  pushId(existingMeta.primarySocialEventId);
  pushId(existingMeta.latestSourceEventId);
  for (const id of incomingIds) pushId(id);
  if (ordered.length <= MAX_GROUPED_SEARCH_EVENT_IDS) return ordered;
  return [ordered[0]!, ...ordered.slice(-(MAX_GROUPED_SEARCH_EVENT_IDS - 1))];
}

/** Extract all linked opaque SocialEvent IDs from an alert's metadata (bounded, deduplicated). */
export function extractLinkedSearchEventIds(metadata: unknown): string[] {
  return mergeSearchSourceEventIds(asMetaObject(metadata), []);
}

/**
 * Whether an alert row is a server-issued flagged-search alert from `/v1/content/search-event`.
 * Requires the server-reserved `bodyKey === "alertBodySearchFlagged"` (which `lib/alerts.ts` strips
 * from untrusted `/v1/alerts/internal` metadata), so a device cannot forge search-alert linkage.
 */
export function isSearchAlertMetadata(metadata: unknown): boolean {
  const m = asMetaObject(metadata);
  return m.bodyKey === "alertBodySearchFlagged";
}

function mergeConcernTypes(existing: unknown, incoming: string[]): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  const add = (raw: unknown) => {
    if (typeof raw !== "string") return;
    const trimmed = raw.trim();
    if (!trimmed || seen.has(trimmed)) return;
    seen.add(trimmed);
    out.push(trimmed);
  };
  if (Array.isArray(existing)) {
    for (const item of existing) add(item);
  }
  for (const item of incoming) add(item);
  return out;
}

function sameEngine(meta: Record<string, unknown>, engineLower: string): boolean {
  const raw = typeof meta.engine === "string" ? meta.engine : "";
  return raw.trim().toLowerCase() === engineLower;
}

export interface RecordFlaggedSearchAlertInput {
  childId: string;
  familyId: string;
  deviceId?: string;
  engine: string;
  /** Accepted for compatibility; never stored on the alert (osra-security#123). */
  url?: string;
  severity: SearchSeverity;
  concernTypes: string[];
  childName?: string;
  sourceEventId?: string;
  /** When the phone read the search, for the parent. Absent when the phone gave no time. */
  message?: MessageTime;
  now?: Date;
}

export interface RecordFlaggedSearchAlertOutcome {
  alertId?: string;
  throttled: boolean;
  escalated: boolean;
  flaggedCount: number;
}

/**
 * #1517: Create or update the active 5-minute search alert for `(childId, engine)` so:
 * 1. Every flagged search alert carries opaque `primarySocialEventId`, `latestSourceEventId`, and
 *    `sourceEventIds` linking to its encrypted `SocialEvent` vault row(s).
 * 2. Throttled flagged searches within the 5-minute window attach to the SAME alert in place
 *    (`sourceEventIds`, `latestSourceEventId`, `flaggedCount`, `concernTypes`, `lastActivityAt`,
 *    plus severity/category escalation if higher) without re-pushing on same-or-lower severity.
 * 3. Neither Alert title/body/metadata nor lock-screen push ever contains plaintext search words
 *    or `previewCipher`.
 */
export async function recordFlaggedSearchAlert(
  input: RecordFlaggedSearchAlertInput,
): Promise<RecordFlaggedSearchAlertOutcome> {
  const now = input.now ?? new Date();
  const engineLower = input.engine.trim().toLowerCase();
  const throttleKey = searchAlertThrottleKey(input.childId, input.engine);
  const redis = getRedis();
  const normalizedConcerns = mergeConcernTypes(undefined, input.concernTypes);

  // #1561 (Codex 7450419264): every grouped read and write runs on the locking transaction's client; publish
  // and push are queued and run only after commit, so a rolled-back grouping never pages a parent.
  const afterCommit: Array<() => Promise<void>> = [];

  const createFreshAlert = async (db: Prisma.TransactionClient): Promise<RecordFlaggedSearchAlertOutcome> => {
    const sourceEventIds = input.sourceEventId ? [input.sourceEventId] : [];
    const isInApp = engineLower === "in_app";
    const isGoogleApp = engineLower === "google_app";
    const engineFallbackLabel = isGoogleApp ? "Google app" : input.engine;
    const stored = await storeAlertOnce({
      childId: input.childId,
      familyId: input.familyId,
      deviceId: input.deviceId,
      severity: input.severity,
      category: normalizedConcerns.includes("self_harm") ? "self_harm" : "ai_concern",
      title: isInApp
        ? "Search query concern inside an app"
        : isGoogleApp
          ? "Search query concern in the Google app"
          : `Search query concern on ${engineFallbackLabel}`,
      body: isInApp
        ? "A concerning search was made inside an app."
        : isGoogleApp
          ? "A concerning search was made in the Google app."
          : `A concerning search was conducted on ${engineFallbackLabel}`,
      bodyKey: "alertBodySearchFlagged",
      params: { engine: input.engine },
      metadata: {
        engine: input.engine,
        concernTypes: normalizedConcerns,
        // osra-security#123: the full search URL can hold the query, so it is never stored on the alert.
        ...(input.sourceEventId ? { primarySocialEventId: input.sourceEventId, latestSourceEventId: input.sourceEventId } : {}),
        ...(sourceEventIds.length > 0 ? { sourceEventIds } : {}),
        ...addEventNotices(null, [input.sourceEventId]),
        flaggedCount: 1,
        ...(input.message ? { newestMessage: input.message } : {}),
      },
      childName: input.childName,
    }, db);
    const alert = stored.alert;
    afterCommit.push(stored.dispatch);
    await redis.set(throttleKey, alert.id, "EX", SEARCH_ALERT_THROTTLE_SECONDS).catch(() => undefined);
    return { alertId: alert.id, throttled: false, escalated: false, flaggedCount: 1 };
  };

  // #1561 (Codex 7448935208, 7449995453 and the private tracker): one authoritative grouping owner per
  // (child, engine). The first write and every later source-event merge run while this transaction holds a
  // Postgres advisory lock, so there is no timed fallback and no unowned write; waiters queue in the
  // database and the lock is released by commit or rollback (no separate compare-and-delete needed).
  const outcome = await prisma.$transaction(
    async (tx) => {
      await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${`search-alert:${throttleKey}`}))`;
      return await groupSearchUnderLock(tx);
    },
    { maxWait: SEARCH_ALERT_LOCK_WAIT_MS, timeout: SEARCH_ALERT_LOCK_TTL_MS },
  );
  for (const run of afterCommit) await run();
  return outcome;

  async function groupSearchUnderLock(db: Prisma.TransactionClient): Promise<RecordFlaggedSearchAlertOutcome> {
  // A new window: nothing is grouping for this (child, engine) yet.
  const activeVal = await redis.get(throttleKey).catch(() => null);
  if (!activeVal) return await createFreshAlert(db);

  // Throttled inside the 5-minute window: locate the active search alert for this (childId, familyId, engine).
  let existing: Alert | null = null;

  if (activeVal !== SEARCH_ALERT_PENDING_SENTINEL && activeVal !== "1") {
    existing = await db.alert.findFirst({
      where: { id: activeVal, childId: input.childId, familyId: input.familyId },
    });
  }

  if (!existing) {
    const windowStart = new Date(now.getTime() - SEARCH_ALERT_THROTTLE_MS);
    const recent = await db.alert.findMany({
      where: {
        childId: input.childId,
        familyId: input.familyId,
        category: { in: ["ai_concern", "self_harm"] },
        createdAt: { gte: windowStart },
      },
      orderBy: { createdAt: "desc" },
      take: 10,
    });
    existing = recent.find((row) => {
      const meta = asMetaObject(row.metadata);
      return isSearchAlertMetadata(meta) && sameEngine(meta, engineLower);
    }) ?? null;
  }

  if (!existing) {
    // Active alert was deleted or never materialized; create a fresh linked alert so the search is not orphaned.
    return await createFreshAlert(db);
  }

  const existingMeta = asMetaObject(existing.metadata);
  const nextSourceEventIds = mergeSearchSourceEventIds(existingMeta, [input.sourceEventId]);
  const primarySocialEventId =
    (typeof existingMeta.primarySocialEventId === "string" && existingMeta.primarySocialEventId.trim()) ||
    nextSourceEventIds[0] ||
    input.sourceEventId;
  const latestSourceEventId = input.sourceEventId ?? (
    typeof existingMeta.latestSourceEventId === "string" ? existingMeta.latestSourceEventId : undefined
  );
  const prevCountRaw = existingMeta.flaggedCount;
  const prevCount =
    typeof prevCountRaw === "number" && Number.isSafeInteger(prevCountRaw) && prevCountRaw >= 1
      ? prevCountRaw
      : Math.max(1, existing.attemptCount ?? 1);
  const nextFlaggedCount = Math.max(prevCount + 1, nextSourceEventIds.length);
  const nextConcernTypes = mergeConcernTypes(existingMeta.concernTypes, normalizedConcerns);
  const prevSeverity = normalizeSeverity(existing.severity);
  const escalated = SEVERITY_RANK[input.severity] > SEVERITY_RANK[prevSeverity];
  const nextSeverity: SearchSeverity = escalated ? input.severity : prevSeverity;
  const nextCategory =
    existing.category === "self_harm" || nextConcernTypes.includes("self_harm")
      ? "self_harm"
      : existing.category;

  // osra-security#123: an older row may still carry the full search URL; a grouped update drops it.
  const { url: _legacyUrl, ...existingMetaWithoutUrl } = existingMeta;
  const nextMetadata: Record<string, unknown> = {
    ...existingMetaWithoutUrl,
    engine: typeof existingMeta.engine === "string" && existingMeta.engine.trim() ? existingMeta.engine : input.engine,
    concernTypes: nextConcernTypes,
    bodyKey: "alertBodySearchFlagged",
    bodyParams: { engine: typeof existingMeta.engine === "string" && existingMeta.engine.trim() ? existingMeta.engine : input.engine },
    ...(primarySocialEventId ? { primarySocialEventId } : {}),
    ...(latestSourceEventId ? { latestSourceEventId } : {}),
    ...(nextSourceEventIds.length > 0 ? { sourceEventIds: nextSourceEventIds } : {}),
    // Which searches are counted here, by the name the chat alerts use (#1603). `sourceEventIds` keeps only 25.
    ...(input.sourceEventId
      ? { appliedDeferredIds: [...(Array.isArray(existingMeta.appliedDeferredIds) ? existingMeta.appliedDeferredIds : []), input.sourceEventId].slice(-100) }
      : {}),
    ...(escalated ? addEventNotices(existingMeta, [input.sourceEventId]) : {}),
    flaggedCount: nextFlaggedCount,
    // Null as soon as one search of the alert has no time, because then nobody knows which is the newest.
    ...(existingMeta.newestMessage
      ? { newestMessage: newestMessageTime([parseMessageTime(existingMeta.newestMessage), input.message]) ?? null }
      : {}),
  };

  const updated = await db.alert.update({
    where: { id: existing.id },
    data: {
      severity: nextSeverity,
      category: nextCategory,
      metadata: nextMetadata as Prisma.InputJsonValue,
      attemptCount: nextFlaggedCount,
      lastActivityAt: now,
      acknowledged: false,
    },
  });

  if (!updated.heldDuringSetup) {
    afterCommit.push(async () => {
      await publishFamilyEvent(input.familyId, {
        type: "alert",
        payload: updated,
        ts: now.toISOString(),
      });
      // Push remains strictly text-free via notifyParentsOfAlert/buildParentAlertMessage and fires
      // inside a throttled window ONLY on a strict severity step-up (e.g., warning -> critical).
      if (escalated) {
        await notifyParentsOfAlert(input.familyId, updated, input.childName);
      }
    });
  }

  return {
    alertId: updated.id,
    throttled: true,
    escalated,
    flaggedCount: nextFlaggedCount,
  };
}
}
