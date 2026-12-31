import type { PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { BATTERY_SETTING_OPENED } from "../lib/batterySettingOpened.js";
import { storeAlertOnce, type KeyedRaiseAlertInput } from "../lib/alerts.js";
import { runDeviceSetupCheck } from "../lib/deviceSetupTransitions.js";
import { getDeviceWakeSender, getPushProviders } from "../lib/push/notify.js";
import { lockDeviceWithOwner } from "../lib/deviceOwnerLock.js";
import { storeAppUninstalledAlert } from "../lib/uninstallAlert.js";
import { deviceDisplayName } from "../lib/deviceDisplayName.js";
import { protectionRunningSince } from "../lib/consent.js";
import { recentRestore } from "../lib/restoreRecord.js";
import { serviceOf } from "../lib/servicePause.js";

/**
 * Device-silence watch (found by the plan-1.9 bypass probe: `pm clear` wipes the agent's pairing with
 * no client-side alert possible — the only witness is the server noticing the device stopped
 * reporting). Every tick, each `online` device whose `lastSeen` is older than `DEVICE_SILENT_MINUTES`
 * gets one `device_silent` alert (critical) and its status set to `offline`, so the parent hears
 * "the phone has not reported for 30 minutes" instead of nothing. A device that reports again goes
 * back to `online` through the telemetry, ping and command-poll writers, which is what re-arms the watch.
 *
 * Vocabulary (audit finding 4): the column is a free string, so the writers are the contract. Telemetry,
 * the command poll (`lib/pollCadence.ts`), the location ping (`routes/location.ts`) and the seed
 * (`scripts/seed.ts`) write `online`; the schema default, pair/claim (which creates a PENDING device,
 * issue #790 — it has not proven itself yet) and this job write `offline`; the parent
 * app and `DeviceStatus` in `packages/shared-types` speak `online`/`offline`/`locked`/`sos`. This job
 * therefore watches `online`, not the `active` it was written against: nothing ever wrote `active`, so
 * the watch matched no device and `pm clear` stayed silent.
 *
 * Same shape as the other jobs: a tick, a Redis `SET NX` claim per (device, silence window) so several
 * API instances do not double-alert, `JOBS_ENABLED=0` for deployments that call
 * `runDeviceSilenceCheck()` from an external cron.
 */

const TICK_MS = 5 * 60_000;

/**
 * The agent's reporting cadences, mirrored from the app because the server cannot ask a device how
 * often it will call (issue #166). The silence window must tolerate at least one missed report, or a
 * healthy phone gets flagged `device_silent` — a critical alert saying the child's phone went silent.
 *
 * `test/device-silence.test.ts` reads the Kotlin sources and fails if either number drifts, so these
 * are not free-standing guesses: `WorkScheduler.kt:48` schedules telemetry every 15 minutes and
 * `LocationService.kt:430` pings every 5 minutes while stationary (the ping is faster, so telemetry
 * is what the window must cover). Since #353 a stationary phone uploads its fixes every 10 minutes and
 * an idle phone that can be woken by push polls every 10 (never more than 15, `IdleCadence.kt`); both
 * still report at least as often as telemetry, so the window is unchanged, and `poll-cadence.test.ts`
 * fails if either outgrows it. The 5-minute job tick (`TICK_MS`) is the server-side sampling
 * granularity and deliberately not part of the floor: a coarse tick delays detection, it does not
 * cause a false one.
 */
export const TELEMETRY_INTERVAL_MINUTES = 15;
export const STATIONARY_PING_INTERVAL_MINUTES = 5;

/** Two telemetry intervals: one late or missed report must not read as silence. */
export const SILENT_MIN_SAFE_MINUTES = 2 * TELEMETRY_INTERVAL_MINUTES;

/** Historic floor, kept so the test-only override cannot be set below something absurd. */
export const SILENT_FLOOR_MINUTES = 5;

/** Test-only escape hatch for the TR-22 hardware row; never for a real deployment. */
export const SILENT_TIGHT_OVERRIDE_ENV = "DEVICE_SILENT_ALLOW_TIGHT";

export interface SilenceConfig {
  /** Effective window after the fallback and the safe-minimum clamp. */
  minutes: number;
  /** Parsed value, or the default when the variable is unset. */
  configured: number;
  /** The variable as given, for warnings (`null` when unset). */
  raw: string | null;
  /** A valid value below the safe minimum that was raised to it. */
  clamped: boolean;
  /** A valid value below the safe minimum kept because the test-only override is set. */
  tightOverride: boolean;
  /** A set value that is not an integer ≥ `SILENT_FLOOR_MINUTES`; the default was used. */
  invalid: boolean;
}

/**
 * The single place the silence policy is decided (issue #166). Defaults keep the pre-#166 behaviour
 * (30 minutes); the only behaviour change is that a too-tight configured window is raised to
 * `SILENT_MIN_SAFE_MINUTES` instead of being accepted, because a false `device_silent` is worse than
 * a late one. `DEVICE_SILENT_ALLOW_TIGHT=1` restores the old floor of 5 for the hardware row and is
 * logged as test-only.
 */
export function resolveSilenceConfig(env: NodeJS.ProcessEnv = process.env): SilenceConfig {
  const raw = env.DEVICE_SILENT_MINUTES;
  const isSet = raw !== undefined && raw.trim() !== "";
  const configured = isSet ? Number(raw) : SILENT_MIN_SAFE_MINUTES;
  const valid = Number.isInteger(configured) && configured >= SILENT_FLOOR_MINUTES;

  if (isSet && !valid) {
    return { minutes: SILENT_MIN_SAFE_MINUTES, configured, raw: raw ?? null, clamped: false, tightOverride: false, invalid: true };
  }
  if (configured >= SILENT_MIN_SAFE_MINUTES) {
    return { minutes: configured, configured, raw: isSet ? (raw ?? null) : null, clamped: false, tightOverride: false, invalid: false };
  }
  if (env[SILENT_TIGHT_OVERRIDE_ENV] === "1") {
    return { minutes: configured, configured, raw: raw ?? null, clamped: false, tightOverride: true, invalid: false };
  }
  return { minutes: SILENT_MIN_SAFE_MINUTES, configured, raw: raw ?? null, clamped: true, tightOverride: false, invalid: false };
}

/** The configured window in minutes. */
export function silentAfterMinutes(env: NodeJS.ProcessEnv = process.env): number {
  return resolveSilenceConfig(env).minutes;
}

/**
 * The startup warning for a configuration that does not leave two telemetry intervals of headroom
 * (or that is not a usable number at all), or `null` when the configuration is safe. Pure so the
 * text can be asserted without capturing the console.
 */
export function silenceConfigWarning(config: SilenceConfig): string | null {
  const cadence = `2 × the ${TELEMETRY_INTERVAL_MINUTES}-minute telemetry cadence (WorkScheduler.kt:48)`;
  if (config.invalid) {
    return `[device-silent] DEVICE_SILENT_MINUTES=${config.raw} is not an integer ≥ ${SILENT_FLOOR_MINUTES}; using ${config.minutes}. The safe minimum is ${SILENT_MIN_SAFE_MINUTES} = ${cadence}.`;
  }
  if (config.tightOverride) {
    return `[device-silent] TEST ONLY — ${SILENT_TIGHT_OVERRIDE_ENV}=1 keeps DEVICE_SILENT_MINUTES=${config.configured}, below the safe minimum ${SILENT_MIN_SAFE_MINUTES} = ${cadence}. A healthy stationary phone can be flagged device_silent (issue #166). Never set this on a real deployment.`;
  }
  if (config.clamped) {
    return `[device-silent] DEVICE_SILENT_MINUTES=${config.configured} is below the safe minimum ${SILENT_MIN_SAFE_MINUTES} = ${cadence}; clamped to ${config.minutes} so one late report is not read as silence (issue #166). Set ${SILENT_TIGHT_OVERRIDE_ENV}=1 only to measure the floor on a test device.`;
  }
  return null;
}

/** Pure rule: a device is silent when it is marked online but has not been seen for the window. */
export function isSilent(status: string, lastSeen: Date, now: Date, minutes: number): boolean {
  return status === "online" && now.getTime() - lastSeen.getTime() > minutes * 60_000;
}

/**
 * #681: the window is per platform, because the reporting cadence is Apple's, not ours.
 *
 * On Android the agent reports on a schedule we control, and a 30-minute silence is news — that is the
 * `pm clear` case this job was built for. On an iPhone the app is suspended by the OS between wakes, so a
 * healthy phone can be quiet for hours; the same window would raise a *critical* "your child's phone went
 * silent" alert for a phone that is simply in a school bag. Six hours is the documented default, and it
 * is deliberately far above any plausible wake interval rather than tuned to one.
 *
 * Same clamp discipline as the Android window: below [APPLE_SILENT_MIN_SAFE_MINUTES] the value is raised,
 * because a false "the phone may have been removed" is worse than a late true one.
 */
export const APPLE_SILENT_DEFAULT_MINUTES = 360;
export const APPLE_SILENT_MIN_SAFE_MINUTES = 120;
export const APPLE_SILENT_ENV = "DEVICE_SILENT_MINUTES_APPLE";

/**
 * One place that decides what "Apple" means, because two places drifting is how a Mac gets an Android alert:
 * the window and the severity must read the same list (Claude's surviving fault on #705).
 */
export function isApplePlatform(platform: string | null | undefined): boolean {
  return platform === "ios" || platform === "macos";
}

/** Which window applies to a device, from the platform column the writers already set. */
export function silentMinutesForPlatform(platform: string | null | undefined, androidMinutes: number, env: NodeJS.ProcessEnv = process.env): number {
  if (!isApplePlatform(platform)) return androidMinutes;
  const raw = env[APPLE_SILENT_ENV];
  const parsed = raw === undefined ? APPLE_SILENT_DEFAULT_MINUTES : Number.parseInt(raw, 10);
  if (!Number.isFinite(parsed)) return Math.max(APPLE_SILENT_DEFAULT_MINUTES, androidMinutes);
  // Never shorter than the Android window: whoever raises DEVICE_SILENT_MINUTES to 180 must not thereby
  // make an iPhone fire at 120 and be the *first* phone declared removed (Claude on #705).
  return Math.max(parsed, APPLE_SILENT_MIN_SAFE_MINUTES, androidMinutes);
}

export interface SilenceRun {
  checked: number;
  alerted: string[];
}

export const UNINSTALL_PROBE_DEFAULT_MINUTES = 5;
export const UNINSTALL_PROBE_MIN_MINUTES = 2;
/**
 * #1487 (Ahmed 3 Dec, "5 to 6 minutes is too slow"): a device that has just reported losing device admin
 * is the one case where the uninstall alert matters most, and waiting the ordinary 5 minutes of quiet on
 * a 5-minute tick is what produced the delay. Such a device is probed after this many minutes instead.
 */
export const UNINSTALL_PROBE_PRECURSOR_MINUTES = 1;
/** How recent an admin-removal/precursor alert must be for the fast path above. */
export const UNINSTALL_PROBE_PRECURSOR_LOOKBACK_MS = 30 * 60_000;
/** Dedicated probe cadence: the generic silence check ticks every 5 minutes, which alone caps the alert. */
const PROBE_TICK_MS = 60_000;
const ADMIN_REMOVAL_LOOKBACK_MS = 24 * 60 * 60_000;
const UNINSTALL_PRECURSOR_TYPES = new Set([
  "device_admin_removed",
  "protection_removed_for_uninstall",
  // ADR-0098: Device admin is off for about a minute, so OSRA could be removed then. Only until it is on again.
  BATTERY_SETTING_OPENED,
]);

export function uninstallProbeAfterMinutes(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.DEVICE_UNINSTALL_PROBE_MINUTES;
  const parsed = raw === undefined ? UNINSTALL_PROBE_DEFAULT_MINUTES : Number.parseInt(raw, 10);
  if (!Number.isFinite(parsed)) return UNINSTALL_PROBE_DEFAULT_MINUTES;
  return Math.max(parsed, UNINSTALL_PROBE_MIN_MINUTES);
}

/**
 * An iPhone is asked at most once an hour while it answers. Apple advises two or three silent pushes an hour and holds
 * them back when an app gets more. Each answer renews `lastSeen` and starts the steps again, so the five minutes above
 * meant about ten pushes an hour to a healthy iPhone, and a Lock or Pause can wait behind them.
 */
export const APPLE_UNINSTALL_PROBE_ENV = "DEVICE_UNINSTALL_PROBE_MINUTES_APPLE";
export const APPLE_UNINSTALL_PROBE_DEFAULT_MINUTES = 60;
export const APPLE_UNINSTALL_PROBE_MIN_MINUTES = 15;

/** Minutes of quiet before the first question to a device of this platform. Only iPhones differ from [otherMinutes]. */
export function uninstallProbeMinutesFor(platform: string | null | undefined, otherMinutes: number, env: NodeJS.ProcessEnv = process.env): number {
  if (platform !== "ios") return otherMinutes;
  const raw = env[APPLE_UNINSTALL_PROBE_ENV];
  const parsed = raw === undefined || raw.trim() === "" ? APPLE_UNINSTALL_PROBE_DEFAULT_MINUTES : Number(raw);
  if (!Number.isInteger(parsed)) return APPLE_UNINSTALL_PROBE_DEFAULT_MINUTES;
  // Longer than an hour is not a setting: the parent would learn of a removal later than agreed.
  return Math.min(Math.max(parsed, APPLE_UNINSTALL_PROBE_MIN_MINUTES), APPLE_UNINSTALL_PROBE_DEFAULT_MINUTES);
}

/** How far back a quiet device is still probed for an uninstall (the ladder's last step is 24 h). */
export const UNINSTALL_PROBE_LOOKBACK_MS = 26 * 60 * 60_000;

/** Minutes of quiet at which a device is probed again: first step is the configured probe minutes. */
export const UNINSTALL_PROBE_LADDER_MINUTES = [10, 20, 40, 90, 180, 360, 720, 1440] as const;

/**
 * Index of the probe step a device quiet for [quietMs] has reached, or -1 before the first one. The
 * first step is [firstMinutes] (5 by default); later steps come from [UNINSTALL_PROBE_LADDER_MINUTES].
 */
export function uninstallProbeStep(quietMs: number, firstMinutes: number): number {
  const quietMinutes = quietMs / 60_000;
  if (quietMinutes < firstMinutes) return -1;
  let step = 0;
  for (const m of UNINSTALL_PROBE_LADDER_MINUTES) {
    if (m > firstMinutes && quietMinutes >= m) step += 1;
  }
  return step;
}

/**
 * #1305 Item 23: proactively probe quiet devices with a silent wake (`{ w: "1" }`) after
 * `UNINSTALL_PROBE_DEFAULT_MINUTES` (5 min), so an uninstalled child app surfaces FCM/APNs
 * `UNREGISTERED` within minutes instead of waiting 30 minutes for a generic silence guess. An iPhone
 * is asked after an hour ([uninstallProbeMinutesFor]).
 * A still-installed phone wakes quietly and refreshes `lastSeen` with no alert.
 */
export async function runDeviceUninstallProbe(
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): Promise<string[]> {
  // A test may mock the push module without this export, and vitest's mock throws on the access
  // rather than returning undefined; failing open keeps a probe tick from crashing the scheduler.
  let providerCount = 0;
  try {
    providerCount = getPushProviders().size;
  } catch {
    return [];
  }
  if (providerCount === 0) return [];
  const probeMinutes = uninstallProbeAfterMinutes(env);
  // The candidate window starts at the FASTEST first step any device may take; the per-device window is
  // applied below, so a device with no precursor still waits its full quiet period.
  const probeCutoff = new Date(now.getTime() - Math.min(probeMinutes, UNINSTALL_PROBE_PRECURSOR_MINUTES) * 60_000);
  const lookback = new Date(now.getTime() - UNINSTALL_PROBE_LOOKBACK_MS);
  // Ahmed's 1499 fail 5: a device already marked offline (or quiet before the uninstall) was never probed
  // again, and FCM can accept the first push after an uninstall before it reports UNREGISTERED. So every
  // quiet device that still has a token is probed once per step of a widening ladder, online or offline.
  const candidates = await prisma.device.findMany({
    where: { status: { in: ["online", "offline"] }, pushToken: { not: null }, lastSeen: { lt: probeCutoff, gte: lookback } },
    select: { id: true, lastSeen: true, pushToken: true, platform: true },
  });
  const probed: string[] = [];
  const wake = getDeviceWakeSender();
  // #1487 (Codex review): one batched lookup for the whole tick, not a query per quiet device.
  const tickCandidates = candidates.filter((d) => d.pushToken);
  const fastPath = await precursorDeviceIds(tickCandidates.map((d) => d.id), now);
  for (const d of tickCandidates) {
    // A phone that just lost device admin is probed after one minute of quiet.
    const firstMinutes = fastPath.has(d.id) ? UNINSTALL_PROBE_PRECURSOR_MINUTES : uninstallProbeMinutesFor(d.platform, probeMinutes, env);
    const step = uninstallProbeStep(now.getTime() - d.lastSeen.getTime(), firstMinutes);
    if (step < 0) continue;
    const claim = await getRedis()
      .set(`jobs:uninstall-probe:${d.id}:${d.lastSeen.toISOString()}:${step}`, now.toISOString(), "EX", 2 * 24 * 3600, "NX")
      .catch(() => null);
    if (claim !== "OK") continue;
    await wake(d.id, "uninstall-probe").catch(() => undefined);
    probed.push(d.id);
  }
  return probed;
}

/**
 * #1487: true when this device has itself reported a tamper precursor (admin removed / protection removed
 * for uninstall) inside the fast-path lookback. Read-only and fail-open: a query error keeps the ordinary
 * five-minute window rather than inventing a fast path.
 */
export function isUninstallPrecursor(metadata: unknown): boolean {
  if (typeof metadata !== "object" || metadata === null || Array.isArray(metadata)) return false;
  const { type, adminOnAgainAt } = metadata as Record<string, unknown>;
  if (type === BATTERY_SETTING_OPENED && adminOnAgainAt) return false;
  return typeof type === "string" && UNINSTALL_PRECURSOR_TYPES.has(type);
}

/**
 * Devices with a qualifying precursor inside the lookback, in ONE query.
 *
 * Codex's exact-head review (5 Dec): the first version read only the single newest tamper event, so a
 * routine tamper event arriving after the admin removal hid the precursor and the device fell back to
 * the five-minute window. This filters by type over a bounded window instead of trusting recency, and
 * batches the lookup so the one-minute tick does not add a query per quiet device.
 */
export async function precursorDeviceIds(
  deviceIds: readonly string[],
  now: Date = new Date(),
  client: PrismaClient = prisma,
): Promise<Set<string>> {
  const found = new Set<string>();
  if (deviceIds.length === 0) return found;
  try {
    const rows = await client.alert.findMany({
      where: {
        deviceId: { in: [...deviceIds] },
        category: "tamper",
        createdAt: { gte: new Date(now.getTime() - UNINSTALL_PROBE_PRECURSOR_LOOKBACK_MS) },
      },
      select: { deviceId: true, metadata: true },
    });
    for (const row of rows ?? []) {
      // Alert.deviceId is nullable (family-level alerts); only a device-bound row can be a precursor.
      if (row.deviceId && isUninstallPrecursor(row.metadata)) found.add(row.deviceId);
    }
  } catch {
    // Fail open: no device takes the fast path when the lookup fails.
    return new Set();
  }
  return found;
}

/** Single-device convenience over [precursorDeviceIds], used by the tests and by callers outside the tick. */
export async function hasUninstallPrecursor(
  deviceId: string,
  now: Date = new Date(),
  client: PrismaClient = prisma,
): Promise<boolean> {
  const ids = await precursorDeviceIds([deviceId], now, client);
  return ids.has(deviceId);
}

async function hadRecentAdminRemoval(deviceId: string, now: Date): Promise<boolean> {
  if (typeof prisma.alert?.findFirst !== "function") return false;
  const since = new Date(now.getTime() - ADMIN_REMOVAL_LOOKBACK_MS);
  try {
    const recent = await prisma.alert.findFirst({
      where: { deviceId, category: "tamper", createdAt: { gte: since } },
      orderBy: { createdAt: "desc" },
      select: { id: true, metadata: true },
    });
    if (isUninstallPrecursor(recent?.metadata)) return true;
    // The battery steps stopped halfway stay a sign until Device admin is on again, also under a newer alert: after
    // ten minutes "A permission is missing" follows them.
    const batterySteps = await prisma.alert.findMany({
      where: {
        deviceId,
        category: "tamper",
        createdAt: { gte: since },
        metadata: { path: ["type"], equals: BATTERY_SETTING_OPENED },
      },
      select: { metadata: true },
    });
    return (batterySteps ?? []).some((row) => isUninstallPrecursor(row.metadata));
  } catch {
    return false;
  }
}

interface SilentDevice {
  id: string;
  childId: string;
  platform: string;
  model: string;
  displayName: string | null;
  lastSeen: Date;
  child: { familyId: string; displayName: string };
}

function deviceSilentAlert(d: SilentDevice, elapsedMinutes: number, windowMinutes: number): KeyedRaiseAlertInput {
  const isApple = isApplePlatform(d.platform);
  return {
    childId: d.childId,
    familyId: d.child.familyId,
    deviceId: d.id,
    // A phone that is off for six hours is not an emergency; a critical alarm there teaches parents to
    // ignore the one that matters, the Android `pm clear` silence (#705 review).
    severity: isApple ? "warning" : "critical",
    category: "tamper",
    title: "Device stopped reporting",
    // The sentence names the time the phone has ACTUALLY been quiet, not the window that fired: a parent
    // reading "360 minutes" about a phone unseen for seven hours is being told something untrue in the one
    // number they will act on. The window goes in the metadata, where the test and the audit read it.
    body: `${deviceDisplayName(d, d.model)} has not reported for ${elapsedMinutes} minutes. The agent may have been removed, its data wiped, or the device switched off.`,
    bodyKey: "alertBodyDeviceSilent",
    params: { model: deviceDisplayName(d, d.model), minutes: elapsedMinutes },
    metadata: {
      type: "device_silent",
      // The app and the reports can tell the two apart without a schema change (#705 review).
      window: isApple ? "apple" : "android",
      lastSeen: d.lastSeen.toISOString(),
      silentMinutes: windowMinutes,
    },
    childName: d.child.displayName,
  };
}

export async function runDeviceSilenceCheck(now: Date = new Date(), env: NodeJS.ProcessEnv = process.env): Promise<SilenceRun> {
  // #1305 Item 23: fast silent wake probe runs first when push providers are active, so an
  // uninstalled app with a registered push token alerts explicitly within minutes.
  await runDeviceUninstallProbe(now, env).catch((err) => {
    console.error("[device-uninstall-probe] tick failed", err);
  });
  const minutes = silentAfterMinutes(env);
  // The SQL cutoff uses the SHORTEST window in play; each device's own window is then tested below. Doing
  // it the other way round — one cutoff for everyone — would either miss every Android silence or let an
  // Apple device be judged by a 30-minute rule.
  const shortest = Math.min(minutes, silentMinutesForPlatform("ios", minutes, env));
  const cutoff = new Date(now.getTime() - shortest * 60_000);
  const devices = await prisma.device.findMany({
    where: { status: "online", lastSeen: { lt: cutoff } },
    select: { id: true, status: true, lastSeen: true, childId: true, model: true, displayName: true, platform: true, child: { select: { familyId: true, displayName: true } } },
  });
  const alerted: string[] = [];
  // While protection is off the server refuses every report, so `lastSeen` stands still and proves nothing: no
  // alert and no change of status. After a new start the normal time counts from that start. Whether protection is
  // off is the server's own record; nothing a phone sends can silence this watch. The uninstall probe above is
  // separate and still reports a removed app.
  const runningSince = await protectionRunningSince(devices.map((d) => d.childId), now);
  // After a restore every phone's last report is old. The time counts from the opening of the server.
  const openedAt = devices.length > 0 ? (await recentRestore(now))?.openedAt : undefined;
  for (const d of devices) {
    const windowMinutes = silentMinutesForPlatform(d.platform, minutes, env);
    const since = runningSince.get(d.childId);
    if (!since) continue;
    let quietSince = new Date(Math.max(since.getTime(), d.lastSeen.getTime(), openedAt?.getTime() ?? 0));
    if (!isSilent(d.status, quietSince, now, windowMinutes)) continue;
    // #2024: the same during a pause of the plan, or a silence that began in it would never be told. Only the sign of
    // an uninstall counts then. A pause that can't be read changes nothing here.
    const service = await serviceOf({ familyId: d.child.familyId }).catch(() => null);
    const paused = service?.state === "paused";
    if (service?.lastPausedAt && !paused) {
      quietSince = new Date(Math.max(quietSince.getTime(), service.since.getTime()));
      if (!isSilent(d.status, quietSince, now, windowMinutes)) continue;
    }
    if (paused && !(await hadRecentAdminRemoval(d.id, now))) continue;
    // One alert per silence episode: the claim lives until the device is seen again (TTL as a backstop).
    const claimKey = `jobs:device-silent:${d.id}:${d.lastSeen.toISOString()}`;
    const claim = await getRedis()
      .set(claimKey, now.toISOString(), "EX", 7 * 24 * 3600, "NX")
      .catch(() => null);
    if (claim !== "OK") continue;
    const adminRemoved = await hadRecentAdminRemoval(d.id, now);
    const elapsedMinutes = Math.round((now.getTime() - quietSince.getTime()) / 60_000);
    // #1305 Item 23 (Codex 7318677781): the offline transition and the alert are ONE transaction, and the Redis
    // claim is released if it fails, so the next tick retries instead of having used up its only attempt. A failure
    // stays with its device: the round goes on.
    let dispatch: null | (() => Promise<void>);
    try {
      dispatch = await prisma.$transaction(async (tx) => {
        // The device's family and child first, as every writer does. Gone meanwhile: nothing to mark or tell.
        if (!(await lockDeviceWithOwner(tx, { deviceId: d.id, childId: d.childId, familyId: d.child.familyId }))) return null;
        const marked = await tx.device.updateMany({
          // A heartbeat can refresh lastSeen without changing the online status.
          where: { id: d.id, status: "online", lastSeen: d.lastSeen },
          data: { status: "offline" },
        });
        if (marked.count === 0) return null;
        const stored = adminRemoved
          ? await storeAppUninstalledAlert(
              {
                deviceId: d.id,
                childId: d.childId,
                familyId: d.child.familyId,
                childName: d.child.displayName,
                model: deviceDisplayName(d, d.model),
                signal: "admin_removed_then_silent",
                discriminator: d.lastSeen.toISOString(),
              },
              tx,
            )
          : await storeAlertOnce(deviceSilentAlert(d, elapsedMinutes, windowMinutes), tx);
        return stored.dispatch;
      });
    } catch (err) {
      await getRedis().del(claimKey).catch(() => undefined);
      console.error(`[device-silent] ${adminRemoved ? "admin-removed escalation" : "silence alert"} failed; claim released for retry`, err);
      continue;
    }
    if (!dispatch) continue;
    await dispatch().catch(() => undefined);
    alerted.push(d.id);
  }
  // ADR-0047: the same exported runner serves in-process ticks and external cron. Setup evaluation is
  // isolated so a setup-alert failure cannot suppress the established device-silence result.
  await runDeviceSetupCheck(now).catch((err) => {
    console.error("[device-setup] tick failed", err);
  });
  return { checked: devices.length, alerted };
}

let timer: NodeJS.Timeout | null = null;
let probeTimer: NodeJS.Timeout | null = null;

export function startDeviceSilenceScheduler(env: NodeJS.ProcessEnv = process.env): void {
  const config = resolveSilenceConfig(env);
  // Warn at boot even when the in-process scheduler is off: with JOBS_ENABLED=0 the same value is
  // read by an external cron, and a too-tight window is exactly as misleading there. Tests stay quiet.
  if (env.NODE_ENV !== "test") {
    const warning = silenceConfigWarning(config);
    if (warning) console.warn(warning);
  }
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  const tick = () => runDeviceSilenceCheck(new Date(), env).catch((err) => console.error("[device-silent] tick failed", err));
  timer = setInterval(tick, TICK_MS);
  timer.unref();
  // #1487: the uninstall probe gets its own one-minute tick. The generic silence check stays at five
  // minutes — its 30-minute window is about not crying wolf — but a critical "protection is gone" alert
  // must not be capped by that cadence. Claims inside the probe keep repeated ticks idempotent.
  // A test may mock the push module without providers, and vitest's mock throws on a missing export
  // rather than returning undefined, so this asks once inside a try.
  let pushActive = false;
  try {
    pushActive = getPushProviders().size > 0;
  } catch {
    pushActive = false;
  }
  if (pushActive) {
    probeTimer = setInterval(
      () => runDeviceUninstallProbe(new Date(), env).catch((err) => console.error("[device-uninstall-probe] tick failed", err)),
      PROBE_TICK_MS,
    );
    probeTimer.unref();
  }
  console.log(`[device-silent] scheduler started (after=${config.minutes}m, tick=${TICK_MS / 60000}m, probe=${PROBE_TICK_MS / 1000}s)`);
}

export function stopDeviceSilenceScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
  if (probeTimer) clearInterval(probeTimer);
  probeTimer = null;
}
