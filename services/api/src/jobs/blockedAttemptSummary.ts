import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { notifyParentsOfAlert } from "../lib/push/notify.js";
import { holdSocialPushBudget, nextPushDelivery, socialAlertWindowSeconds } from "../lib/socialAlertWindow.js";
import { BLOCKED_GROUP_CATEGORIES, blockedBudgetName, parseBlockedGroup } from "../lib/blockedAttemptWindow.js";

/**
 * #1222: the grouped half of the #1139 rule for blocked sites and apps. Every tick, a run whose budget was
 * spent and whose summary is due gets ONE summary push per (child, kind): the newest row pushes, older rows
 * of the same group are marked summarised without a second push. A summary closes the (child, kind) budget
 * for one more window, so attempts right after it are grouped into the next summary.
 */
export const BLOCKED_SUMMARY_TICK_MS = 30_000;
const LOOKBACK_MS = 24 * 60 * 60_000;

export interface BlockedSummaryPushed {
  alertId: string;
  childId: string;
  kind: string;
  delta: number;
  groupedAlertIds?: string[];
}

export async function runBlockedAttemptSummarySweep(
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): Promise<{ checked: number; pushed: BlockedSummaryPushed[] }> {
  const nowMs = now.getTime();
  const nowIso = now.toISOString();
  const rows = await prisma.alert.findMany({
    where: {
      category: { in: [...BLOCKED_GROUP_CATEGORIES] },
      // #2519: query by `lastActivityAt` rather than `createdAt` so a day card created early in the day
      // (e.g. 00:05) with a late try at 23:58 due at 00:08 is still picked up after midnight.
      lastActivityAt: { gte: new Date(nowMs - LOOKBACK_MS) },
      heldDuringSetup: false,
      // A summary must never put an answered request back on Home (#1433, #1711).
      accessRequestResolution: { is: null },
      timeRequestResolution: { is: null },
    },
    include: {
      child: { select: { familyId: true, displayName: true } },
      accessRequestResolution: { select: { alertId: true } },
      timeRequestResolution: { select: { alertId: true } },
    },
    orderBy: { lastActivityAt: "desc" },
  });
  if (!Array.isArray(rows)) return { checked: 0, pushed: [] };

  const redis = getRedis();
  const windowSeconds = socialAlertWindowSeconds(env);
  const pushed: BlockedSummaryPushed[] = [];

  type SweepRow = (typeof rows)[number];
  type GroupCandidate = {
    row: SweepRow;
    familyId: string;
    childName: string | undefined;
    rawMeta: Record<string, unknown>;
    group: NonNullable<ReturnType<typeof parseBlockedGroup>>;
    delta: number;
    isRequest: boolean;
    claimed?: boolean;
  };
  const groups = new Map<string, GroupCandidate[]>();

  for (const row of rows) {
    if (row.accessRequestResolution || row.timeRequestResolution) continue;
    const familyId = row.child?.familyId;
    if (!familyId || !row.childId) continue;
    const rawMeta = (row.metadata && typeof row.metadata === "object" && !Array.isArray(row.metadata)
      ? row.metadata
      : {}) as Record<string, unknown>;
    const group = parseBlockedGroup(rawMeta);
    if (!group?.summaryPending || !group.summaryDueAt) continue;
    const isTimeRequest = rawMeta.requestType === "time";
    if (isTimeRequest && (row.acknowledged || group.pushedCount > 0)) continue;
    const dueMs = Date.parse(group.summaryDueAt);
    if (!Number.isFinite(dueMs) || dueMs > nowMs) continue;
    const delta = (row.attemptCount ?? 1) - group.pushedCount;
    if (delta <= 0) continue;

    const isAppAccessRequest =
      row.category === "app_blocked" &&
      (rawMeta.requestType === "access" ||
        (rawMeta.requestType == null && row.title === "Access requested"));
    const groupKey = `${row.childId}:${group.kind}`;
    const bucket = groups.get(groupKey) ?? [];
    bucket.push({
      row,
      familyId,
      childName: row.child?.displayName ?? undefined,
      rawMeta,
      group,
      delta,
      isRequest: isAppAccessRequest || isTimeRequest,
    });
    groups.set(groupKey, bucket);
  }

  const ensureClaim = async (c: GroupCandidate): Promise<boolean> => {
    if (c.claimed !== undefined) return c.claimed;
    const claim = await redis
      .set(`jobs:blocked-summary:${c.row.id}:${c.group.summaryDueAt}`, nowIso, "EX", windowSeconds, "NX")
      .catch(() => null);
    c.claimed = claim === "OK";
    return c.claimed;
  };

  const applySummaryWrite = async (c: GroupCandidate, carrierId: string | null, requireUnread: boolean) => {
    if (!(await ensureClaim(c))) return { status: "denied" as const };
    const willPush = carrierId === null;
    const nextGroup = {
      ...c.group,
      pushedCount: c.row.attemptCount ?? 1,
      summaryPending: false,
      summaryPushedAt: nowIso,
      lastPushAt: nowIso,
    };
    delete (nextGroup as { summaryDueAt?: string }).summaryDueAt;
    const nextMetadata: Record<string, unknown> = {
      ...c.rawMeta,
      blockGroup: nextGroup,
      summaryDelta: c.delta,
      // Delivery fields change only on the row whose push fires (#1139 parent contract).
      ...(willPush ? nextPushDelivery(c.rawMeta, nowIso) : { summaryGroupedInto: carrierId }),
    };
    // Compare-and-set on count, resolutions, requests, and (in pass 1) unread state (#1975).
    const res = await prisma.alert.updateMany({
      where: {
        id: c.row.id,
        attemptCount: c.row.attemptCount,
        accessRequestResolution: { is: null },
        timeRequestResolution: { is: null },
        ...(requireUnread || c.isRequest ? { acknowledged: false } : {}),
      },
      data: { metadata: nextMetadata as Prisma.InputJsonValue },
    });
    if (res.count !== 1) return { status: "conflict" as const };
    const updated = await prisma.alert.findUnique({ where: { id: c.row.id } });
    // Skip an absent reread before publishing realtime events, grouping, pushing, or holding the budget (#1973).
    if (!updated) return { status: "absent" as const };
    return { status: "ok" as const, updated };
  };

  const emitCarrier = async (c: GroupCandidate, updated: SweepRow | Awaited<ReturnType<typeof prisma.alert.findUnique>>) => {
    await publishFamilyEvent(c.familyId, { type: "alert", payload: updated, ts: nowIso });
    await notifyParentsOfAlert(c.familyId, updated!, c.childName);
    await holdSocialPushBudget(redis, c.row.childId!, blockedBudgetName(c.group.kind), env);
    const item: BlockedSummaryPushed = {
      alertId: c.row.id,
      childId: c.row.childId!,
      kind: c.group.kind,
      delta: c.delta,
    };
    pushed.push(item);
    return item;
  };

  const candidateLatestMs = (c: GroupCandidate): number => {
    const groupMs = Date.parse(c.group.latestAt);
    if (Number.isFinite(groupMs)) return groupMs;
    const activityMs = c.row.lastActivityAt instanceof Date ? c.row.lastActivityAt.getTime() : Number.NaN;
    return Number.isFinite(activityMs) ? activityMs : c.row.createdAt.getTime();
  };

  for (const candidates of groups.values()) {
    // #2519: pick the carrier by latest try (`latestAt` / `lastActivityAt`), not `createdAt`, so an
    // older day card with a fresher try wins over a card created later with an earlier last try.
    candidates.sort((a, b) => candidateLatestMs(b) - candidateLatestMs(a));
    let carrier: BlockedSummaryPushed | null = null;
    const deferred: GroupCandidate[] = [];
    let carrierIndex = candidates.length;

    // Pass 1: select the newest confirmed live unread row as carrier.
    for (let i = 0; i < candidates.length; i += 1) {
      const c = candidates[i]!;
      const outcome = await applySummaryWrite(c, null, true);
      if (outcome.status === "ok") {
        carrier = await emitCarrier(c, outcome.updated);
        carrierIndex = i;
        break;
      }
      if (outcome.status === "conflict") {
        deferred.push(c);
      }
    }

    // Pass 2: if no unread candidate won, walk deferred rows until one succeeds and rereads live.
    let companions: GroupCandidate[] = [];
    if (carrier) {
      companions = [...deferred, ...candidates.slice(carrierIndex + 1)];
    } else {
      for (let j = 0; j < deferred.length; j += 1) {
        const c = deferred[j]!;
        const outcome = await applySummaryWrite(c, null, false);
        if (outcome.status !== "ok") continue;
        carrier = await emitCarrier(c, outcome.updated);
        companions = deferred.slice(j + 1);
        break;
      }
    }

    if (!carrier) continue;

    for (const c of companions) {
      const outcome = await applySummaryWrite(c, carrier.alertId, false);
      if (outcome.status !== "ok") continue;
      await publishFamilyEvent(c.familyId, { type: "alert", payload: outcome.updated, ts: nowIso });
      carrier.delta += c.delta;
      (carrier.groupedAlertIds ??= []).push(c.row.id);
    }
  }

  if (pushed.length > 0 && env.NODE_ENV !== "test") {
    // Counts only: never a host, an app name or a child name.
    console.log(`[blocked-attempt-summary] sent ${pushed.length} summary push(es)`);
  }
  return { checked: rows.length, pushed };
}

let timer: NodeJS.Timeout | null = null;

export function startBlockedAttemptSummaryScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  const tick = () =>
    runBlockedAttemptSummarySweep(new Date(), env).catch((err) => console.error("[blocked-attempt-summary] tick failed", err));
  timer = setInterval(tick, BLOCKED_SUMMARY_TICK_MS);
  timer.unref();
  console.log(`[blocked-attempt-summary] scheduler started (tick=${BLOCKED_SUMMARY_TICK_MS / 1000}s)`);
}

export function stopBlockedAttemptSummaryScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
