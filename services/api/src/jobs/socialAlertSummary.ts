import type { Alert, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { MAY_READ_ALERTS, notifyParentsOfAlert } from "../lib/push/notify.js";
import { parentsWhoSawAll, summarySkipsSeenLines } from "../lib/seenLines.js";
import {
  formatSocialAlertBody,
  getContactKeySalt,
  holdSocialPushBudget,
  NOTICES_PER_PERSON,
  nextPushDelivery,
  parseSocialWindowMetadata,
  SOCIAL_PENDING_RELEASE_SCRIPT,
  SOCIAL_SEVERITY_RANK,
  socialAlertContentKind,
  socialAlertDisplayApp,
  socialAlertWindowMs,
  socialAlertWindowSeconds,
  replayDeferredSocialObservations,
  reviewedCountOf,
  waitingSourceEventIds,
  type SocialWindowMetadata,
  type SocialWindowRedisState,
} from "../lib/socialAlertWindow.js";
import { personNoticesKey, readPersonNotices, writePersonNotices } from "../lib/toldMessages.js";

/**
 * Window-close summary push scheduler for throttled social alerts (issue #1029).
 *
 * Mirrors `jobs/pendingDevices.ts` and `jobs/deviceSilence.ts`:
 * - Polls on a short interval (`SOCIAL_SUMMARY_TICK_MS = 30 s`) for per-contact social alert
 *   windows whose `windowEndsAt` has elapsed with `flaggedCount > pushedCount`.
 * - A shared Redis claim per child and app admits one summary worker per window. An additional
 *   per-alert claim guards row rollover.
 * - Sends at most one lock-screen-safe summary push per closed window (via `notifyParentsOfAlert`,
 *   which emits zero message text and zero contact names), updates the alert row in place, and
 *   opens a fresh 10-minute window on that push, in which it is the first of up to three notifications
 *   per person (ADR-0091). It counts only the messages that did not notify by themselves.
 * - Issue #1139: summaries are grouped per (child, app). When several per-contact windows of the
 *   same child + app close in one sweep, every row is updated but only ONE push fires (on the most
 *   recent row), which carries fresh `pushDeliveryId` / `pushDeliverySeq`. Cadence comes from
 *   `SOCIAL_ALERT_SUMMARY_MINUTES` (default 10, clamped 1..60).
 * - ADR-0088 (#1139): a parent who had every line of the summary on the screen gets no push for it. When that is
 *   true for all of them, the row is closed without a push and without a new window, so the next message is
 *   announced at once.
 *   Only with `SUMMARY_SKIPS_SEEN_LINES_ENABLED=true`.
 * - Honors `JOBS_ENABLED=0` and `NODE_ENV=test`; exports `runSocialAlertSummarySweep()` for tests.
 */

export const SOCIAL_SUMMARY_TICK_MS = 30_000;

/**
 * Atomic conditional rollover for the per-contact Redis throttle key (Redis 5.0.14 compatible;
 * Codex review of #1033). Writes the post-summary window ONLY when the key is absent (expired)
 * or still belongs to this same alert; if a newer window (`__pending__` or a newer `alertId`)
 * already claimed the key before a delayed sweep ran, leaves the newer window untouched.
 */
export const SOCIAL_WINDOW_ROLLOVER_SCRIPT = `
local cur = redis.call('GET', KEYS[1])
if (not cur) or string.find(cur, ARGV[1], 1, true) then
  redis.call('SET', KEYS[1], ARGV[2], 'EX', tonumber(ARGV[3]))
  return 1
end
return 0
`;
const LOOKBACK_MS = 24 * 60 * 60_000;

export interface SocialSummaryPushedItem {
  alertId: string;
  childId: string;
  app: string;
  delta: number;
  /** Other alert rows of the same (child, app) folded into this one push (#1139). */
  groupedAlertIds?: string[];
}

export interface SocialSummarySweepRun {
  checked: number;
  pushed: SocialSummaryPushedItem[];
}

/** One alert row whose window closed with lines no push has announced. */
interface DueRow {
  row: Alert;
  rawMeta: Record<string, unknown> | null;
  meta: SocialWindowMetadata;
  delta: number;
  familyId: string;
  childId: string;
  childName: string | undefined;
  /** The lines the summary is about, or null when they can't be named, or when the alert is urgent. */
  pendingLines: string[] | null;
}

/**
 * ADR-0088 (#1139): who needs no push because every line of this summary, over all its alerts, was on their screen.
 * Any doubt (an unknown line, an urgent alert, a failed read) means nobody is skipped.
 */
async function whoSawTheGroup(
  group: readonly DueRow[],
  env: NodeJS.ProcessEnv,
): Promise<{ skipParentIds: string[]; nobodyLeft: boolean }> {
  const nobody = { skipParentIds: [], nobodyLeft: false };
  if (!summarySkipsSeenLines(env)) return nobody;
  const lines: string[] = [];
  for (const { pendingLines } of group) {
    if (!pendingLines) return nobody;
    lines.push(...pendingLines);
  }
  try {
    const saw = new Set(await parentsWhoSawAll(lines));
    if (saw.size === 0) return nobody;
    const parents = await prisma.parent.findMany({
      where: { familyId: group[0]!.familyId, ...MAY_READ_ALERTS },
      select: { id: true },
    });
    const skipParentIds = parents.map((parent) => parent.id).filter((id) => saw.has(id));
    return { skipParentIds, nobodyLeft: skipParentIds.length > 0 && skipParentIds.length === parents.length };
  } catch {
    return nobody;
  }
}

export async function runSocialAlertSummarySweep(
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): Promise<SocialSummarySweepRun> {
  const nowMs = now.getTime();
  const nowIso = now.toISOString();
  const lookback = new Date(nowMs - LOOKBACK_MS);

  const candidates = await prisma.alert.findMany({
    where: {
      category: { in: ["social_concern", "gaming_chat"] },
      createdAt: { gte: lookback },
    },
    include: {
      child: { select: { familyId: true, displayName: true } },
    },
  });

  if (!Array.isArray(candidates)) {
    return { checked: 0, pushed: [] };
  }

  const pushed: SocialSummaryPushedItem[] = [];
  const redis = getRedis();
  const windowMs = socialAlertWindowMs(env);
  const windowSeconds = socialAlertWindowSeconds(env);
  // #1139: newest first, so the single grouped push per (child, app) lands on the latest row.
  const ordered = [...candidates].sort((a, b) => {
    const at = new Date((a as { createdAt?: Date | string }).createdAt ?? 0).getTime();
    const bt = new Date((b as { createdAt?: Date | string }).createdAt ?? 0).getTime();
    return bt - at;
  });
  const pushedByGroup = new Map<string, SocialSummaryPushedItem>();
  const claimedGroups = new Set<string>();

  // First everything that is due, by child and app, so that one decision covers all lines of the one push.
  const groups = new Map<string, DueRow[]>();
  for (const candidate of ordered) {
    const childInfo = (candidate as { child?: { familyId?: string; displayName?: string | null } | null }).child;
    const familyId = childInfo?.familyId;
    const row = familyId
      ? await replayDeferredSocialObservations(candidate, {
          familyId,
          childName: childInfo?.displayName,
          now,
        }).catch(() => candidate)
      : candidate;
    const rawMeta = (row.metadata && typeof row.metadata === "object" && !Array.isArray(row.metadata)
      ? row.metadata
      : null) as Record<string, unknown> | null;
    const meta = parseSocialWindowMetadata(rawMeta);
    if (!meta || !meta.summaryPending) continue;
    const endsAtMs = Date.parse(meta.windowEndsAt);
    if (!Number.isFinite(endsAtMs) || endsAtMs > nowMs) continue;
    const coveredCount = Math.max(meta.pushedCount, reviewedCountOf(rawMeta, meta.flaggedCount));
    const delta = meta.flaggedCount - coveredCount;
    if (delta <= 0) continue;

    if (!familyId || !row.childId) continue;

    const groupKey = `${row.childId}:${meta.app.trim().toLowerCase()}`;
    const due: DueRow = {
      row, rawMeta, meta, delta, familyId, childId: row.childId, childName: childInfo?.displayName ?? undefined,
      pendingLines: row.severity === "critical" ? null : waitingSourceEventIds(rawMeta, meta.flaggedCount, coveredCount),
    };
    const group = groups.get(groupKey);
    if (group) group.push(due);
    else groups.set(groupKey, [due]);
  }

  for (const [groupKey, group] of groups) {
    // Claim the whole child/app group before claiming any contact row, so a
    // second worker cannot summarize a different contact during this window.
    const groupClaim = await redis.set(`jobs:social-summary-group:${groupKey}`, nowIso, "EX", windowSeconds, "NX")
      .catch(() => null);
    if (groupClaim !== "OK") continue;
    claimedGroups.add(groupKey);
    const { skipParentIds, nobodyLeft } = await whoSawTheGroup(group, env);

    for (const { row, rawMeta, meta, delta, familyId, childId, childName } of group) {
      const claimKey = `jobs:social-summary:${row.id}:${meta.windowEndsAt}`;
      const claim = await redis.set(claimKey, nowIso, "EX", windowSeconds, "NX").catch(() => null);
      if (claim !== "OK") continue;

      const asItWas = {
        id: row.id,
        acknowledged: row.acknowledged,
        attemptCount: row.attemptCount,
        metadata: { equals: rawMeta as Prisma.InputJsonValue },
      };
      if (nobodyLeft) {
        await prisma.alert.updateMany({
          where: asItWas,
          data: { metadata: {
            ...rawMeta, pushedCount: meta.flaggedCount, waitingSourceEventIds: [], summaryPending: false,
          } as Prisma.InputJsonValue },
        });
        await redis.eval(SOCIAL_PENDING_RELEASE_SCRIPT, 1, claimKey, nowIso).catch(() => undefined);
        continue;
      }

      const groupPush = pushedByGroup.get(groupKey);
      const willPush = !groupPush;
      const nextWindowEndsAt = new Date(nowMs + windowMs).toISOString();
      const contentKind = socialAlertContentKind({
        appName: meta.app,
        source: typeof rawMeta?.source === "string" ? rawMeta.source : undefined,
        contentKind: rawMeta?.contentKind,
        videoId: rawMeta?.videoId,
      });
      const nextBody =
        contentKind === "content"
          ? formatSocialAlertBody({
              count: meta.flaggedCount,
              displayApp: socialAlertDisplayApp(meta.app, meta.secondCopy === true),
              contentKind,
              isInitial: false,
            })
          : undefined;
      const nextMetadata: Record<string, unknown> = {
        ...(rawMeta ?? {}),
        contentKind,
        pushedCount: meta.flaggedCount,
        waitingSourceEventIds: [],
        // ADR-0091: the summary is the first notification of the next ten minutes, for every person in it.
        noticesLeft: NOTICES_PER_PERSON - 1,
        summaryPending: false,
        summaryPushed: true,
        summaryDelta: delta,
        summaryPushedAt: nowIso,
        windowStartedAt: nowIso,
        windowEndsAt: nextWindowEndsAt,
        // Delivery fields change ONLY on the row whose push actually fires (#1139 parent contract).
        ...(willPush
          ? nextPushDelivery(rawMeta, nowIso)
          : { pushDeliverySeq: rawMeta?.pushDeliverySeq ?? 0, summaryGroupedInto: groupPush!.alertId }),
      };

      // A review or a new observation can make the old snapshot stale before it is sent.
      const change = {
        where: asItWas,
        data: {
          ...(nextBody !== undefined ? { body: nextBody } : {}),
          metadata: nextMetadata as Prisma.InputJsonValue,
        },
      };
      // The skipped parents are written with the delivery itself, so no phone can read one without the other.
      const updated = willPush && skipParentIds.length > 0
        ? await prisma.$transaction(async (tx) => {
            const result = await tx.alert.updateMany(change);
            if (result.count === 1) {
              await tx.alertSummarySkip.createMany({
                data: skipParentIds.map((parentId) => ({
                  parentId, alertId: row.id, deliveryId: String(nextMetadata.pushDeliveryId),
                })),
              });
            }
            return result;
          })
        : await prisma.alert.updateMany(change);
      if (updated.count !== 1) {
        await redis.eval(SOCIAL_PENDING_RELEASE_SCRIPT, 1, claimKey, nowIso).catch(() => undefined);
        continue;
      }
      const updatedAlert = { ...row, ...(nextBody !== undefined ? { body: nextBody } : {}), metadata: nextMetadata };

      // Atomically start the next 10-minute window at this summary push ONLY if no newer window has
      // already claimed this contact's throttle key (Codex #1033 review). If a delayed sweep runs
      // after a newer alert opened, the newer window stays active and untouched.
      if (meta.contactKey) {
        const throttleKey = `social:alert:${childId}:${meta.app.trim().toLowerCase()}:${meta.contactKey}`;
        const nextState: SocialWindowRedisState = {
          alertId: row.id,
          windowStartedAt: nowIso,
          windowEndsAt: nextWindowEndsAt,
          pushedSeverity: meta.pushedSeverity,
        };
        const payload = JSON.stringify(nextState);
        const expectedToken = `"alertId":${JSON.stringify(row.id)}`;
        const evalRes = await redis
          .eval(SOCIAL_WINDOW_ROLLOVER_SCRIPT, 1, throttleKey, expectedToken, payload, String(windowSeconds))
          .catch(() => null);
        if (evalRes !== 0 && evalRes !== 1) {
          // Fallback for unit-test mocks that don't stub `eval`: still atomic NX, never overwrites a newer key.
          await redis.set(throttleKey, payload, "EX", windowSeconds, "NX").catch(() => undefined);
        }
        // The same for the count that all alerts of this person share. A newer message that opened it stays the first.
        const personKey = personNoticesKey(
          { childId, appName: meta.app, secondCopy: meta.secondCopy === true, contact: meta.contact }, getContactKeySalt(env));
        if (!(await readPersonNotices(redis, personKey, nowMs))) {
          await writePersonNotices(redis, personKey, {
            used: 1, until: nowMs + windowMs, rank: SOCIAL_SEVERITY_RANK[meta.pushedSeverity],
          }, nowMs);
        }
      }

      await publishFamilyEvent(familyId, { type: "alert", payload: updatedAlert, ts: nowIso });
      if (!willPush) {
        groupPush!.delta += delta;
        (groupPush!.groupedAlertIds ??= []).push(row.id);
        continue;
      }
      await notifyParentsOfAlert(familyId, updatedAlert, childName, ...(skipParentIds.length > 0 ? [{ skipParentIds }] : []));
      await holdSocialPushBudget(redis, childId, meta.app, env);
      const item: SocialSummaryPushedItem = { alertId: row.id, childId, app: meta.app, delta };
      pushedByGroup.set(groupKey, item);
      pushed.push(item);
    }
  }

  // A group with no successful summary can try again on the next sweep.
  for (const groupKey of claimedGroups) {
    if (!pushedByGroup.has(groupKey)) {
      await redis.eval(SOCIAL_PENDING_RELEASE_SCRIPT, 1, `jobs:social-summary-group:${groupKey}`, nowIso)
        .catch(() => undefined);
    }
  }

  if (pushed.length > 0 && env.NODE_ENV !== "test") {
    // Count only — never log contact names, message text, or child names.
    console.log(`[social-alert-summary] sent ${pushed.length} window-close summary push(es)`);
  }

  return { checked: candidates.length, pushed };
}

let timer: NodeJS.Timeout | null = null;

export function startSocialAlertSummaryScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  const tick = () =>
    runSocialAlertSummarySweep(new Date(), env).catch((err) =>
      console.error("[social-alert-summary] tick failed", err),
    );
  timer = setInterval(tick, SOCIAL_SUMMARY_TICK_MS);
  timer.unref();
  console.log(`[social-alert-summary] scheduler started (tick=${SOCIAL_SUMMARY_TICK_MS / 1000}s)`);
}

export function stopSocialAlertSummaryScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
