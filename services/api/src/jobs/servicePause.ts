import type { FamilyPurchase, ServicePause } from "@prisma/client";
import { prisma } from "../db.js";
import { raiseAlertOnce } from "../lib/alerts.js";
import { deviceDisplayName } from "../lib/deviceDisplayName.js";
import { effectiveDeviceStatus } from "../lib/deviceStatus.js";
import { isValidTimeZone, localParts } from "../lib/digestSchedule.js";
import { getEmailSender, type EmailSender } from "../lib/email/index.js";
import { pauseWarningEmail } from "../lib/email/templates.js";
import { serializable } from "../lib/entitlement.js";
import { nextEnforcementAt } from "../lib/planGate.js";
import { notifyParentsOfAlert } from "../lib/push/notify.js";
import { announceService } from "../lib/pausedDevices.js";
import { beginPause, endingOf, holdOf, OVER, planPause, resumeService, servicePauseEnabled, TRIAL_WARNING_MS, WITHOUT_STORE, type Hold, type PauseReason } from "../lib/servicePause.js";
import { TRIAL_DAYS } from "../lib/trial.js";
import { askAgain, recheckStoresFromEnv, type RecheckStores } from "./billingRecheck.js";

/**
 * #2024: pause protection when a store says that a payment failed for good or that the plan is over, and only after every
 * parent was warned.
 *
 * Off unless `PLAN_PAUSE_ENABLED=true`, which needs Karim's yes. With it off this job ends every pause there is.
 *
 * 1. The store says "on hold", "paused" or "over", and no other plan covers the family: a time is set and the parents are
 *    warned. A plan that will not renew is announced while it is still on, and once more 48 hours before.
 * 2. At that time the store is asked once more. Without an answer nothing is paused.
 *    A free trial (#2484) has no store: its own date ends it. Only a payment that has not cleared yet is asked about.
 * 3. A payment ends the pause at once, in `entitlement.ts`, not here.
 */

const HOUR_MS = 60 * 60_000;
const DAY_MS = 24 * HOUR_MS;
const TICK_MS = 10 * 60_000;
/** Longer than a run takes. If a server stops in the middle, another goes on after this. */
const LEASE_MS = 30 * 60_000;

/** Approved by Karim, 23 December 2026 (#617): at least 48 hours between the last parent's warning and the pause. */
export const WARNING_MS = 48 * HOUR_MS;
/** Room to try an e-mail again without moving the announced time. */
const RETRY_ROOM_MS = 6 * HOUR_MS;
/** An end known longer than this before the last warning gets a warning at once too. Otherwise two would come on one day. */
const EARLY_MS = DAY_MS;
/** Approved by Karim, 23 December 2026 (#617): more than 2% of paying families, or more than 5 if that is higher, within 24 hours stops the job. */
export const massPauseLimit = (payingFamilies: number): number => Math.max(5, payingFamilies * 0.02);
/** Trials that may pause within 24 hours beyond the ones that began that long ago, before a person is called. For trials the team made longer. */
const TRIALS_MARGIN = 5;
/** A pause begins during this hour of the family's day. If the server was down then, it waits for the next day. */
const PAUSE_HOUR = 10;

const FROM_STORE = { source: { notIn: [...WITHOUT_STORE] } };
/** A payment that never cleared bought nothing. */
const BOUGHT = { ...FROM_STORE, status: { notIn: ["pending", "abandoned"] } };

type Log = (event: string, fields?: Record<string, unknown>) => void;
const logLine: Log = (event, fields) => console.log(JSON.stringify({ event, ...fields }));

export interface PauseDeps {
  enabled: boolean;
  stores: RecheckStores;
  sender?: EmailSender;
  clock?: () => Date;
  log?: Log;
}

type Run = Required<PauseDeps>;

export async function runServicePause(deps: PauseDeps): Promise<void> {
  const run: Run = { sender: getEmailSender(), clock: () => new Date(), log: logLine, ...deps };
  const now = run.clock();
  const lease = new Date(now.getTime() + LEASE_MS);
  const { count } = await prisma.pauseControl.updateMany({ where: { id: 1, leaseUntil: { lte: now } }, data: { leaseUntil: lease } });
  if (count !== 1) return;
  try {
    if (run.enabled) {
      await pauseFamilies(run);
      await watchTrials(run);
    } else await endAll(run);
  } finally {
    await prisma.pauseControl.updateMany({ where: { id: 1, leaseUntil: lease }, data: { leaseUntil: new Date(0) } });
  }
}

async function endAll(run: Run): Promise<void> {
  const rows = await prisma.servicePause.findMany({ where: { OR: [{ state: "paused" }, { pausesAt: { not: null } }] } });
  for (const { familyId } of rows) {
    if (!(await serializable((tx) => resumeService(tx, familyId, run.clock())))) continue;
    run.log("service_pause.ended", { familyId, reason: "switched_off" });
    await announceService(familyId);
  }
}

/**
 * Trials don't count for the stop, because they end every day by themselves. So two alarms call a person instead. They
 * stop nothing: every family had its 48 hours.
 */
async function watchTrials(run: Run): Promise<void> {
  const now = run.clock().getTime();
  // Such a row is never warned about and never paused (`plausibleTrial`). Somebody has to repair it.
  const [broken] = await prisma.$queryRaw<{ trials: number; familyId: string | null }[]>`
    SELECT count(*)::int AS "trials", min("family_id"::text) AS "familyId" FROM "family_purchases"
    WHERE "source" = 'trial' AND "status" = 'active'
      AND ("period_started_at" IS NULL OR "expires_at" IS NULL OR "expires_at" - "period_started_at" < ${TRIAL_DAYS * 24} * interval '1 hour')`;
  if (broken.trials > 0) run.log("service_pause.trial_not_plausible", { ...broken });

  const [begun, began] = await Promise.all([
    begunSince(new Date(now - DAY_MS)),
    // By the day the row was written, which a wrong start or end does not change. The pause comes up to a day and an
    // hour after the end, and counts for a day. One hour more for a change of the clocks.
    prisma.familyPurchase.count({
      where: { source: "trial", status: "active", createdAt: { gte: new Date(now - (TRIAL_DAYS + 2) * DAY_MS - 2 * HOUR_MS), lte: new Date(now - TRIAL_DAYS * DAY_MS) } },
    }),
  ]);
  const paused = begun.filter((pause) => !pause.paidBefore).length;
  if (paused > began + TRIALS_MARGIN) run.log("service_pause.trials_unexplained", { paused, began });
}

/** The pauses that began after [day]. `paidBefore`: for a family that had bought a plan by then, so not for a trial. */
async function begunSince(day: Date): Promise<{ paidBefore: boolean }[]> {
  const begun = await prisma.servicePause.findMany({
    where: { lastPausedAt: { gt: day } },
    select: { lastPausedAt: true, family: { select: { purchases: { where: BOUGHT, select: { createdAt: true } } } } },
  });
  return begun.map(({ lastPausedAt, family }) => ({ paidBefore: family.purchases.some((row) => row.createdAt <= lastPausedAt!) }));
}

async function pauseFamilies(run: Run): Promise<void> {
  const control = await prisma.pauseControl.findUniqueOrThrow({ where: { id: 1 } });
  if (control.stoppedAt) {
    // Said again on every run, so the alarm lasts as long as the stop. Nobody is warned either: the reason may be a fault.
    run.log("service_pause.stopped", { since: control.stoppedAt.toISOString() });
    return;
  }
  const [held, planned] = await Promise.all([
    prisma.familyPurchase.findMany({
      where: { source: { not: "grant" }, OR: [{ status: { in: ["on_hold", "paused", ...OVER] } }, { status: "active", autoRenews: false, NOT: { source: "trial", expiresAt: { gt: new Date(run.clock().getTime() + TRIAL_WARNING_MS) } } }], family: { NOT: { servicePause: { state: "paused" } } } },
      select: { familyId: true }, distinct: ["familyId"],
    }),
    prisma.servicePause.findMany({ where: { pausesAt: { not: null } }, select: { familyId: true } }),
  ]);
  const due: { pause: ServicePause; hold: Hold<FamilyPurchase> }[] = [];
  for (const familyId of new Set([...held, ...planned].map((row) => row.familyId))) {
    try {
      const ready = await prepare(run, familyId);
      if (ready) due.push(ready);
    } catch (err) {
      // One family's fault must not keep the others from their warning.
      run.log("service_pause.failed", { familyId, error: (err as Error).name });
    }
  }
  if (due.length === 0) return;

  const now = run.clock();
  const released = control.releasedAt ?? new Date(0);
  const day = new Date(Math.max(now.getTime() - DAY_MS, released.getTime()));
  const [begun, paying] = await Promise.all([
    begunSince(day),
    prisma.familyPurchase.findMany({ where: { status: { in: ["active", "grace", "on_hold", "paused"] }, ...FROM_STORE }, select: { familyId: true }, distinct: ["familyId"] }),
  ]);
  // A person has looked at the ones that were due when the job was released.
  // Trials end every day by themselves, so they are no sign of a fault. A family that bought only after its pause was one.
  const wouldPause = begun.filter((pause) => pause.paidBefore).length + due.filter(({ pause, hold }) => hold.row.source !== "trial" && pause.pausesAt! > released).length;
  if (wouldPause > massPauseLimit(paying.length)) {
    await prisma.pauseControl.update({ where: { id: 1 }, data: { stoppedAt: now } });
    run.log("service_pause.stopped", { since: now.toISOString(), wouldPause, paying: paying.length });
    return;
  }
  for (const { pause, hold } of due) {
    const { familyId } = pause;
    try {
      const ask = hold.row.source === "trial" ? await prisma.familyPurchase.findMany({ where: { familyId, status: "pending", ...FROM_STORE } }) : [hold.row];
      for (const row of ask) await askAgain(run.stores, row, run.clock(), run.log);
      if (!(await serializable((tx) => beginPause(tx, pause, run.clock())))) continue;
      run.log("service_pause.began", { familyId, version: pause.version + 1 });
      await announceService(familyId);
    } catch (err) {
      // Not the error's text: it can carry what was sent.
      run.log("service_pause.not_confirmed", { familyId, error: (err as Error).name });
    }
  }
}

/** Bring one family up to date. Answers the pause when it may begin now. */
async function prepare(run: Run, familyId: string): Promise<{ pause: ServicePause; hold: Hold<FamilyPurchase> } | null> {
  const now = run.clock();
  const [rows, family, stored] = await Promise.all([
    prisma.familyPurchase.findMany({ where: { familyId } }),
    prisma.family.findUnique({ where: { id: familyId }, select: { timezone: true, parents: { select: { id: true, email: true, role: true, createdAt: true } } } }),
    prisma.servicePause.findUnique({ where: { familyId } }),
  ]);
  if (!family || stored?.state === "paused") return null;
  const hold = holdOf(rows, now) ?? endingOf(rows, now);
  if (!hold || hold.row.storeRefHash === stored?.excusedRef) {
    if (stored?.pausesAt) await serializable((tx) => resumeService(tx, familyId, now, stored.excusedRef));
    return null;
  }
  const soonest = new Date(now.getTime() + WARNING_MS + RETRY_ROOM_MS);
  const at = nextEnforcementAt(hold.endsAt && hold.endsAt > soonest ? hold.endsAt : soonest, zoneOf(family));
  // Another reason, or an end that came sooner (a refund), needs new words and a new time.
  const same = stored?.pausesAt && stored.storeRefHash === hold.row.storeRefHash && stored.reason === hold.reason && stored.pausesAt <= at;
  const announced = same ? stored : null;
  const lastCall = announced && !announced.reminded && announced.pausesAt! <= soonest;
  if (announced?.warnedAt && !announced.reminded && !lastCall) return null;
  if (announced?.warnedAt && announced.reminded) {
    const due = announced.pausesAt! <= now && now.getTime() - announced.warnedAt.getTime() >= WARNING_MS;
    return due && localParts(now, zoneOf(family)).hour === PAUSE_HOUR ? { pause: announced, hold } : null;
  }
  // Somebody has not been warned yet. Too late for 48 hours means a new time, and a new warning for everyone.
  const inTime = announced && announced.pausesAt!.getTime() - now.getTime() >= WARNING_MS;
  const pausesAt = inTime ? announced.pausesAt! : at;
  const early = hold.reason === "ended" && pausesAt.getTime() - soonest.getTime() > EARLY_MS;
  const pause = inTime && !lastCall
    ? announced
    : await serializable((tx) => planPause(tx, familyId, hold, pausesAt, !early, now));
  await warn(run, pause, hold, family);
  return null;
}

const zoneOf = (family: { timezone: string }) => (isValidTimeZone(family.timezone) ? family.timezone : "UTC");

/** Platforms whose app can send an SOS. The others get no "SOS still works" line. */
const HAS_SOS = new Set(["android", "windows"]);
/** Platforms whose lock screen takes the parent PIN. The Android and iPhone ones do not have it. */
const OPENS_WITH_PIN = new Set(["windows"]);

async function warn(run: Run, pause: ServicePause, hold: Hold<FamilyPurchase>, family: { timezone: string; parents: { id: string; email: string; role: string }[] }): Promise<void> {
  const { familyId } = pause;
  const [told, devices] = await Promise.all([
    prisma.pauseWarning.findMany({ where: { familyId } }),
    prisma.device.findMany({ where: { child: { familyId }, pairedAt: { not: null }, protectionRemovedAt: null }, orderBy: { id: "asc" } }),
  ]);
  // As the parents' app shows it. A silent device may have no OSRA any more, so nothing is promised for it.
  const offline = (device: (typeof devices)[number]) => effectiveDeviceStatus(device, run.clock()) === "offline";
  const facts = {
    pausesAt: pause.pausesAt!,
    timeZone: zoneOf(family),
    store: hold.row.source === "app_store" ? ("app_store" as const) : ("google_play" as const),
    reason: hold.reason,
    reminder: pause.reminded,
    trial: hold.row.source === "trial",
    // Null once it is over.
    endsAt: hold.row.status === "active" && hold.endsAt && hold.endsAt > run.clock() ? hold.endsAt : null,
    platforms: [...new Set(devices.map((device) => device.platform))],
    offline: devices.filter(offline).map((device) => ({
      name: deviceDisplayName(device), since: device.lastSeen, opensWithPin: OPENS_WITH_PIN.has(device.platform),
    })),
    withSos: devices.filter((device) => HAS_SOS.has(device.platform) && !offline(device)).map((device) => deviceDisplayName(device)),
  };
  let missing = 0;
  for (const parent of family.parents) {
    const before = told.find((row) => row.parentId === parent.id);
    if (before) {
      if (!before.sentAt) missing++;
      continue;
    }
    const message = pauseWarningEmail(parent.email, { ...facts, owner: parent.role === "owner" });
    message.idempotencyKey = `service-pause:${familyId}:${parent.id}:${pause.pausesAt!.toISOString()}:${hold.reason}:${pause.reminded}`;
    const result = await run.sender.send(message).catch(() => ({ ok: false as const, retryable: true }));
    // A sender that only writes to the log has warned nobody.
    const sent = result.ok && !("delivered" in result && result.delivered === false);
    if (!sent) missing++;
    // An address that refuses for good is not asked again before the next announced time.
    if (sent || (!result.ok && !result.retryable)) {
      await prisma.pauseWarning.create({ data: { familyId, parentId: parent.id, sentAt: sent ? run.clock() : null } });
    }
  }
  await push(pause, facts);
  if (missing > 0 || family.parents.length === 0) {
    run.log("service_pause.not_warned", { familyId, parents: missing });
    return;
  }
  await prisma.servicePause.updateMany({ where: { familyId, pausesAt: pause.pausesAt, state: "running" }, data: { warnedAt: run.clock() } });
  run.log("service_pause.announced", { familyId, pausesAt: pause.pausesAt!.toISOString() });
}

/** Once for each announced time, whatever the parents chose for other notifications: it is about losing protection. */
async function push(pause: ServicePause, { pausesAt, reason, trial }: { pausesAt: Date; reason: PauseReason; trial: boolean }): Promise<void> {
  const body = {
    payment: "The last payment didn't go through. Open the family plan to see when protection pauses.",
    store_paused: "The family's subscription is paused in the store. Open the family plan to see when protection pauses.",
    ended: "Open the family plan to see when protection stops.",
  }[reason];
  const { alert, deduplicated } = await raiseAlertOnce({
    childId: null,
    familyId: pause.familyId,
    severity: "critical",
    category: "service_pause",
    // For an app that does not know this category yet. The Parent app's own words come with its part of #2024.
    title: reason !== "ended" ? "Protection will pause soon" : pause.reminded ? "Protection will stop soon" : trial ? "Your free trial is ending" : "Your family plan is ending",
    body,
    // The Parent app picks its own words by the type.
    metadata: { type: reason !== "ended" ? "pause_announced" : pause.reminded ? "stop_announced" : trial ? "trial_ending" : "plan_ending", pausesAt: pausesAt.toISOString() },
    dedupeKey: `service-pause:${pause.familyId}:${pausesAt.toISOString()}:${reason}:${pause.reminded}`,
    skipPush: true,
  });
  if (!deduplicated) await notifyParentsOfAlert(pause.familyId, alert, undefined, { bypassPrefs: true });
}

let timer: NodeJS.Timeout | null = null;

export function startServicePauseScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || timer) return;
  const enabled = servicePauseEnabled(env);
  const tick = async () => {
    try {
      await runServicePause({ enabled, stores: enabled ? await recheckStoresFromEnv(env) : {} });
    } catch (err) {
      console.error("[service-pause] run failed", (err as Error).name);
    }
  };
  timer = setInterval(() => void tick(), TICK_MS);
  timer.unref?.();
}

export function stopServicePauseScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
