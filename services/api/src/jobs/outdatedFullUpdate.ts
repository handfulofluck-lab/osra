import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { raiseAlertOnce } from "../lib/alerts.js";
import { CapabilitiesSchema, resolvePendingFullUpdate } from "../lib/capabilities.js";

/**
 * #1646: 24-hour old-version backstop alert for Child Full Android devices.
 *
 * When a child declines or cancels the installer, `FullUpdater$ResultReceiver` posts `update_declined`
 * immediately. This periodic job covers the cases where no session result ever arrives (phone off,
 * install-updates permission disabled, or worker stalled for 24 h): once a waiting Child Full build
 * has been pending for at least 24 hours with no prior `update_declined` / `update_overdue` alert
 * for that target build, it raises one `alertBodyUpdateOverdue` alert per (device, readyBuild).
 */
export const OUTDATED_UPDATE_BACKSTOP_MS = 24 * 60 * 60 * 1000;
const TICK_MS = 30 * 60_000;
const CLAIM_TTL_SECONDS = 7 * 24 * 3600;

export interface OverdueFullUpdate {
  currentBuild: number;
  readyBuild: number;
  overdueSince: Date;
}

/** Pure rule: returns the overdue pending update when a Full Android device has been behind for >= 24 h. */
export function findOverdueFullUpdate(
  capabilities: unknown,
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): OverdueFullUpdate | null {
  const parsed = CapabilitiesSchema.safeParse(capabilities);
  if (!parsed.success) return null;
  const pending = resolvePendingFullUpdate(parsed.data, env);
  if (!pending?.detectedAt) return null;
  const sinceMs = Date.parse(pending.detectedAt);
  if (!Number.isFinite(sinceMs)) return null;
  if (now.getTime() - sinceMs < OUTDATED_UPDATE_BACKSTOP_MS) return null;
  return {
    currentBuild: pending.currentBuild,
    readyBuild: pending.readyBuild,
    overdueSince: new Date(sinceMs),
  };
}

export function updateDeclinedDedupeKey(deviceId: string, readyBuild: number): string {
  return `${deviceId}|update_declined|${readyBuild}`;
}

/**
 * #1704 (Claude ruling 7642005860): `update_blocked` and `update_overdue` share ONE database
 * unique claim per `(deviceId, readyBuild)` so whichever arrives first — or even when both arrive
 * simultaneously — produces strictly one parent alert and one push. Deliberate `update_declined`
 * keeps its own separate dedupe key unchanged.
 */
export function fullUpdateAttentionDedupeKey(deviceId: string, readyBuild: number): string {
  return `${deviceId}|update_overdue|${readyBuild}`;
}

export function updateBlockedDedupeKey(deviceId: string, readyBuild: number): string {
  return fullUpdateAttentionDedupeKey(deviceId, readyBuild);
}

export function updateOverdueDedupeKey(deviceId: string, readyBuild: number): string {
  return fullUpdateAttentionDedupeKey(deviceId, readyBuild);
}

/** Runs one sweep across active paired Android Full devices. Returns count of overdue alerts raised. */
export async function runOutdatedFullUpdateCheck(
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): Promise<number> {
  const devices = await prisma.device.findMany({
    where: {
      platform: "android",
      pairedAt: { not: null },
      setupCompletedAt: { not: null },
      protectionRemovedAt: null,
    },
    select: {
      id: true,
      childId: true,
      capabilities: true,
      child: { select: { familyId: true, displayName: true } },
    },
  });

  const redis = getRedis();
  let raised = 0;

  for (const device of devices) {
    if (!device.child) continue;
    const overdue = findOverdueFullUpdate(device.capabilities, now, env);
    if (!overdue) continue;

    const declinedKey = updateDeclinedDedupeKey(device.id, overdue.readyBuild);
    const attentionKey = fullUpdateAttentionDedupeKey(device.id, overdue.readyBuild);

    // One-alert-per-version backstop: if the parent was already notified of this build (declined, blocked, or overdue), skip.
    const existing = await prisma.alert.findFirst({
      where: {
        deviceId: device.id,
        category: "update_declined",
        dedupeKey: { in: [declinedKey, attentionKey] },
      },
      select: { id: true },
    });
    if (existing) continue;

    const claim = await redis
      .set(`jobs:outdated-full-update:${device.id}:${overdue.readyBuild}`, now.toISOString(), "EX", CLAIM_TTL_SECONDS, "NX")
      .catch(() => "OK");
    if (claim !== "OK") continue;

    const childName = device.child.displayName;
    const { deduplicated } = await raiseAlertOnce({
      childId: device.childId,
      familyId: device.child.familyId,
      deviceId: device.id,
      severity: "warning",
      category: "update_declined",
      title: "OSRA is on an old version",
      body: `${childName}'s phone is on an old OSRA version. The old version keeps protecting meanwhile.`,
      bodyKey: "alertBodyUpdateOverdue",
      params: { childName },
      dedupeKey: attentionKey,
      childName,
      metadata: {
        type: "update_overdue",
        installedBuild: overdue.currentBuild,
        targetBuild: overdue.readyBuild,
      },
    });
    if (!deduplicated) raised += 1;
  }

  return raised;
}

export function startOutdatedFullUpdateJob(env: NodeJS.ProcessEnv = process.env): () => void {
  if (env.JOBS_ENABLED === "0") return () => {};
  const tick = () =>
    runOutdatedFullUpdateCheck(new Date(), env).catch((err) => {
      console.error("[outdated-full-update] tick failed", err);
    });
  const timer = setInterval(tick, TICK_MS);
  timer.unref?.();
  return () => clearInterval(timer);
}
