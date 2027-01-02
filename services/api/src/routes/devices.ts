import { randomBytes, randomInt } from "node:crypto";
import { requireVerifiedEmailWhenRequired } from "../middleware/requireVerifiedEmail.js";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import type { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { getRedis, getJson, publishJson, setJson, setJsonNx } from "../redis.js";
import { CHILD_REF, guardianPermissions, requireAuth, requireFamily, requireOwnDevice, requireParent, requirePermission, sanitizeDevice } from "../middleware/requireFamily.js";
import { deviceLargeBodyGate } from "../middleware/largeBody.js";
import { requireConsent } from "../middleware/requireConsent.js";
import { refusedAfterReset } from "../lib/resetWait.js";
import { checkActiveConsent, assertDeviceReadAllowed, assertProcessingAllowed } from "../lib/consent.js";
import { storeOneUploadAtATime, withoutStoredEvents } from "../lib/repeatedUpload.js";
import { CONSENT_PERIOD_ENDED, CONSENT_PERIOD_MAX_CHARS, fromEndedPeriod, loadConsentPeriod } from "../lib/consentPeriod.js";
import { digitsSchema, normalizeDigits } from "../lib/digits.js";
import { COMMAND_WAIT_HEADER, commandWaits, mayWait } from "../lib/commandWait.js";
import { noteWaited } from "../lib/requestLog.js";
import { leaveInFlight } from "../middleware/loadShedding.js";
import { SAFE_DIRECTION_COMMANDS, ackDeviceCommand, claimDeviceCommand, claimPendingCommands, claimReleaseCommands, commandReceipt, enqueueDeviceCommand, enqueueFailedDeviceCommand, enqueueResetPin, isReleaseCommand, listDeviceCommands, peekPendingCommands, peekReleaseCommands, takeBackConfirmation } from "../lib/deviceCommands.js";
import { hashParentPin, parentPinRefusalCode } from "../lib/parentPin.js";
import { recentSecurityChange } from "../lib/securityChange.js";
import { ATTRIBUTED_COMMANDS, actingAdultName, withByName } from "../lib/actingAdult.js";
import { BUDGET_WINDOW_MINUTES, RETENTION_MINUTES, countingEnabled, idleBudgetThreshold, readDeviceCounts, summarise, withinBudget } from "../lib/idleBudget.js";
import { LOCATION_GRANT_STATES, locateNowRefusal } from "../lib/locationGrant.js";
import {
  PROTECTION_REMOVED_REASON_UNPAIRED_BY_PARENT_PIN,
  protectionOffAt,
  UNPAIRED_BY_PARENT_PIN_STICKY_MS,
} from "../lib/deviceSetup.js";
import { clearOpenUpdateBlockedAlertsForBuild } from "../lib/updateBlockedRecovery.js";
import { messagePreviewStatuses } from "../lib/incomingPreviews.js";
import { callTextListRefusalFor } from "../lib/callTextList.js";
import { CALL_AND_TEXT_TYPES } from "../lib/marketGate.js";
import { mayConnectDevice } from "../lib/planGate.js";
import { childAccountSinceUpdate, commandRefusal, parseCapabilities, resetPinRefusal, setupFor, withStoredAlwaysOpen, withStoredGroups, withStoredProfiles } from "../lib/capabilities.js";
import {
  POLL_AFTER_HEADER,
  PUSH_TOKEN_HEADER,
  PUSH_TOKEN_NONE,
  PUSH_TOKEN_ON_FILE,
  pollAfterSeconds,
  touchLastSeen,
  type PolledDevice,
} from "../lib/pollCadence.js";
import { HELD_COMMANDS, settleDevice } from "../lib/pausedDevices.js";
import { isPaused } from "../lib/servicePause.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { familyAppliedVersion, rulesAppliedReached } from "../lib/rulesApplied.js";
import {
  activityUsageDay,
  gateActivityEvents,
  readFamilyUsageCalendar,
  recordActivityUsage,
  recordUsageTelemetry,
  recordUsageTelemetryWindows,
  resolveUsageCutoverInTx,
} from "../lib/usageModel.js";
import {
  ISO_LOCAL_DATE_RE,
  MAX_USAGE_WINDOWS_PER_BATCH,
  validateUsageWindows,
} from "../lib/usageWindows.js";
import { siteNamesEnabled, suggestiveSiteAlertsEnabled } from "../lib/siteNames.js";
import { authenticateInternalRequest, HEADER_SIGNATURE, registerRawBodyParser } from "../lib/internalAuth.js";
import { recordSuggestiveSiteVisit, suggestiveSiteVisitSchema } from "../lib/suggestiveSite.js";
import { hasUpdateChannelProof, stagingUpdateChannelEnabled, UPDATE_CHANNEL_HEADER } from "../lib/stagingUpdateChannel.js";

import { DEVICE_TOKEN_TTL_SECONDS } from "../lib/deviceToken.js";
import { markDeviceRevoked } from "../lib/deviceRevocation.js";
import { wakeRevokedDeviceDetached } from "../lib/push/notify.js";
import { AUTH_RATE_LIMIT, PAIR_CLAIM_RATE_LIMIT, PAIR_POLL_RATE_LIMIT } from "../lib/rateLimits.js";
import { checkReauth, ReauthSchema } from "../lib/accountDeletion.js";
import { cleanDeviceText, decideClaim, markPaired, pollSecretMatches, readClaim, readClaimForCode, recordPollMiss, releaseClaim, reserveClaim, takeApprovedClaim } from "../lib/pairApproval.js";
import { raiseAlertOnce } from "../lib/alerts.js";
import { answerComputerZone, recordComputerZone, type ZoneDevice } from "../lib/computerZone.js";
import { confirmUpdate, registerUpdateStart, UpdateConfirmSchema, UpdateStartSchema, type UpdatingDevice } from "../lib/computerUpdate.js";
import { recordPinRelock, recordPinUnlock, type PinUnlockDevice } from "../lib/pinUnlock.js";
import { bootReportBody, decideBootReport, zonedUtcOffsetMinutes } from "../lib/bootReport.js";
import { deviceDisplayName, validateDeviceDisplayName } from "../lib/deviceDisplayName.js";
import {
  alertMissingPermissionsFromReport,
  completeDeviceSetupIfReady,
  evaluateDeviceSetupIncomplete,
  type SetupTransitionDevice,
} from "../lib/deviceSetupTransitions.js";
import { encryptSecret } from "../lib/secretVault.js";
import { markOpenAccessibilityOffAlertsRestored } from "../lib/accessibilityRecovery.js";
import { noteAdminAfterBatterySetting } from "../lib/batterySettingOpened.js";
// Re-exported for existing importers/tests; the constant and its contract live in lib/deviceToken.ts.
export { DEVICE_TOKEN_TTL_SECONDS };

const PLATFORM = z.enum(["android", "ios", "windows", "macos", "chromebook"]);

const RegisterSchema = z.object({
  childId: z.string().min(1),
  platform: PLATFORM,
  model: z.string().min(1),
  osVersion: z.string().min(1),
  pushToken: z.string().optional(),
});

const CommandSchema = z.object({
  command: z.enum([
    "lock",
    "unlock",
    "ring",
    "sos_clear",
    "pause",
    "resume",
    // World-class addendum: internet kill-switch and time-grant commands (#11/#10/#22).
    "pause_internet",
    "resume_internet",
    "bonus_time",
    "wind_down",
    // Plan 1.7: a fresh high-accuracy fix on demand, and the parent-side stop for a ring.
    "locate_now",
    "stop_ring",
    // `show_reset_code` is deliberately NOT here (#305 review, Claude): a parent-issueable command of
    // this name would let any family parent — including a guardian, or the parent being reset — make a
    // child's phone display a fake reset notice with a code they chose. The type is produced only by
    // `POST /v1/auth/mfa/reset/confirm`, through `enqueueDeviceCommand` server-side.
  ]),
  payload: z.record(z.unknown()).optional(),
});

/** #1108: the body of `POST /:id/reset-pin`. The PIN's own rules are `parentPinRefusalCode`'s, not this shape's. */
const ResetPinSchema = z.object({ pin: z.string().min(1).max(32) }).merge(ReauthSchema).strict();

/** #2024: what a device report may say about the child's use of it. During a pause it is dropped and the rest is kept. */
const USAGE_FIELDS = ["totalMinutes", "appUsage", "perAppMinutes", "urls", "usageWindows"] as const;

/** #2024: a fault here must not cost the device its commands. The next check-in tries again. */
const settle = (deviceId: string, childId: string) =>
  settleDevice(deviceId, childId).catch((err: unknown) => console.error("[service-pause] device not settled", (err as Error).name));

const AckSchema = z.object({
  // `lost`: a Windows computer takes back the `ok` it gave to a Lock or Pause.
  status: z.enum(["ok", "failed", "lost"]),
  detail: z.record(z.unknown()).optional(),
});

/**
 * The body of `POST /:id/push-token` — the same field and bounds `POST /v1/me/push-token` accepts
 * (#319). A registration token is not a free-form string we want bounded only by the body limit:
 * FCM/APNs tokens are long, and a short one is a bug in the caller, not a token.
 */
const PushTokenSchema = z.object({ token: z.string().min(20).max(4096) });

const PairSchema = z.object({ childId: z.string().min(1) });

/** `waitedMs`: since the event, by the phone's running clock; at most a year, so that it stays a date. */
const PinReport = z.object({
  id: z.string().uuid(),
  waitedMs: z.number().int().min(0).max(366 * 24 * 3600 * 1000).optional(),
});
/**
 * #2248: `openMinutes` missing means until a parent locks it again. The phone offers 15 and 60; any time up to a day is
 * taken, because a phone drops a refused report for good and would then read as locked while it is open.
 */
const PinUnlockSchema = PinReport.extend({ openMinutes: z.number().int().min(1).max(24 * 60).optional() });
const PinRelockSchema = PinReport.extend({ locked: z.boolean() });

// The parent reads these on the Allow / Deny screen and the phone chose them: cleaned and capped
// (`cleanDeviceText`), and a `model` or `osVersion` with nothing left is refused.
const DeviceText = z.string().max(1000).transform(cleanDeviceText);
const ClaimSchema = z.object({
  code: digitsSchema(6),
  platform: PLATFORM,
  model: DeviceText.pipe(z.string().min(1)),
  osVersion: DeviceText.pipe(z.string().min(1)),
  deviceName: DeviceText.optional().transform((v) => (v ? v : undefined)),
  pushToken: z.string().optional(),
  // Issue #1409: domain-separated SHA-256 hash of ANDROID_ID (stable per-device identifier, 64 lowercase hex chars).
  deviceFingerprint: z.string().regex(/^[0-9a-f]{64}$/).optional(),
  // Issue #81: the phone detected that OSRA's data was cleared on it. A claim still needs a live parent code.
  dataCleared: z.boolean().optional(),
  // ADR-0034 A2: the same strict report a new phone sends in telemetry, so it is described from its
  // first minute. Validated below; a bad one answers 400 and no claim is reserved.
  capabilities: z.unknown().optional(),
});

const PollSchema = z.object({ pollSecret: z.string().min(1).max(200) });

const PAIR_TTL_SECONDS = 600;
const PAIR_MAX_ATTEMPTS = 5;

const TelemetrySchema = z
  .object({
    batteryPct: z.number().int().min(0).max(100).optional(),
    // #830 B3: a day cannot hold more than 1440 minutes per app, and a device has a bounded app list.
    // Without these a broken or hostile client could fill the rollup table with rows and minutes.
    totalMinutes: z.number().int().min(0).max(1440).optional(),
    appUsage: z
      .array(
        z.object({
          packageId: z.string().min(1).max(200),
          minutes: z.number().min(0).max(1440),
        }),
      )
      .max(300)
      .optional(),
    // C1 (Antigravity's review of #901): the field Android actually sends. `TelemetryDto.perAppMinutes` is
    // a `Map<String, Int>`, so every real upload left `appUsage: undefined` and the per-app rollup wrote
    // nothing — the fix would have shipped working tests and an unchanged Flip4. Named here (not only read
    // ad hoc) so `TELEMETRY_READ_FIELDS`, built from this shape, keeps `GET /v1/devices/:id` consistent.
    // #830: the map shape the Android agent sends (`Map<String, Int>`), which `appUsage` above supersedes
    // when both are present. One declaration, not two: the fold of #901 into this branch produced a
    // duplicate key here, and the later literal would have silently replaced the earlier one's typing.
    // Bounds are the two findings' union — a day per app (#830 B3) and a bounded app list.
    perAppMinutes: z
      .record(z.string().min(1).max(200), z.number().min(0).max(1440))
      .refine((value) => Object.keys(value).length <= 300, { message: "at most 300 apps" })
      .optional(),
    urls: z.array(z.string()).optional(),
    timestamp: z.string().datetime().optional(),
    // Issue #867: the instant the phone says it booted (`now - elapsedRealtime`), stable for the life of one
    // boot and therefore a restart detector the 30-minute silence window cannot be. UTC only: the agent's
    // value is an instant, and an offset form would only be another way to write the same one.
    bootedAt: z.string().datetime().optional(),
    // Issue #867 / #884 review: Android's `Settings.Global.BOOT_COUNT`, which increments once per boot and
    // ignores the clock. When both sides carry it, this is what decides a restart — `bootedAt` only dates
    // it — because a child can move the wall clock but not this counter. Bounded to the column's Int32.
    bootCount: z.number().int().min(0).max(2_147_483_647).optional(),
    // Issue #221 (D1): the agent's own classification of its location grant. Optional so an older
    // agent keeps working (the server then leaves the stored value unknown and queues locate_now).
    locationGrant: z.enum(LOCATION_GRANT_STATES).optional(),
    // Issue #475: the rules version the agent has SAVED AND APPLIED, not the one it fetched. Validated
    // against what the server issued for this child before it is stored — a future version is not a
    // report, it is a bug in the caller.
    appliedRulesVersion: z.number().int().min(1).optional(),
    // ADR-0034 A2: validated on its own, below, so a bad report costs the capabilities field and not the
    // whole upload. Typed `unknown` here on purpose — putting the strict schema in this object would make
    // one bad report reject the telemetry beside it.
    capabilities: z.unknown().optional(),
    // ADR-0060 decision 7 (#1683): the OS version as the phone reads it now, so `Device.osVersion` does not stay
    // at its pairing value after an OS update. Cleaned like the claim's (`cleanDeviceText`); typed `unknown`
    // like `capabilities` so a bad value is dropped and never rejects the upload beside it.
    osVersion: z.unknown().optional(),
    // #1729: child's local calendar date at upload time (informational/diagnostic only; Family.timezone remains
    // the single reporting calendar per ADR-0061) and optional midnight-split usage windows.
    childLocalDate: z.string().regex(ISO_LOCAL_DATE_RE, "YYYY-MM-DD").optional(),
    // #442: false while nobody has agreed on the phone that its app list and screen time are sent. Typed
    // `unknown` like `osVersion`: a bad value is ignored and never costs the check-in beside it.
    appInfoShared: z.unknown().optional(),
    // #1133: what a computer's clock says and what its rules follow, `{ now, follows }`. Typed `unknown` like the two above.
    computerZone: z.unknown().optional(),
    usageWindows: z
      .array(
        z.object({
          windowId: z.string().min(1).max(120),
          consentPeriod: z.string().max(CONSENT_PERIOD_MAX_CHARS).nullish(),
          startedAt: z.string().datetime(),
          endedAt: z.string().datetime(),
          childLocalDate: z.string().regex(ISO_LOCAL_DATE_RE, "YYYY-MM-DD"),
          totalMinutes: z.number().int().min(0).max(1440),
          appUsage: z
            .array(
              z.object({
                packageId: z.string().min(1).max(200),
                minutes: z.number().int().min(0).max(1440),
              }),
            )
            .max(300)
            .default([]),
        }),
      )
      .max(MAX_USAGE_WINDOWS_PER_BATCH)
      .optional(),
  })
  .passthrough();

/** ADR-0060: a reported OS version after the claim's cleaning, or null when there is nothing usable. */
function reportedOsVersion(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 1000) return null;
  const cleaned = cleanDeviceText(raw);
  return cleaned.length > 0 ? cleaned : null;
}

/** What `GET /v1/devices/:id` returns from the stored telemetry: the named fields and `receivedAt`. */
const TELEMETRY_READ_FIELDS = new Set<string>([...Object.keys(TelemetrySchema.shape), "receivedAt"]);

const ActivityBatchSchema = z.object({
  events: z
    .array(
      z.object({
        ts: z.string().datetime().optional(),
        // The settings period the event belongs to, as the phone got it with its rules.
        consentPeriod: z.string().max(CONSENT_PERIOD_MAX_CHARS).nullish(),
        // #830: one `lock_period` row per lock the child met (start, end, attempts), decided by Claude
        // on the issue — information, not an alert.
        type: z.enum(["url", "app_usage", "call", "sms", "lock_period"]),
        payload: z.record(z.unknown()),
      }),
    )
    .min(1)
    .max(500),
});

/** Five minutes: the most a device clock may legitimately drift ahead of the server (#260). */
const ACTIVITY_CLOCK_SKEW_MS = 5 * 60_000;

/**
 * Seven days: how far back a reported event time is honoured.
 *
 * The floor is not about the clock, it is about retention. `applyRetention` deletes `ActivityEvent` by
 * `ts < now - RETENTION_DAYS` (90 by default), so an unbounded old timestamp is a *deletion request*: a
 * phone with its clock set back six months uploads a call dated six months ago and the next sweep
 * removes it, and a shorter setback sinks it below the parent's recent list (#260 review). Clamping the
 * floor means an honest phone that was offline for more than a week has its older calls placed at the
 * seven-day mark instead — misdated, but kept, and the parent still sees that they happened.
 */
const ACTIVITY_MAX_AGE_MS = 7 * 24 * 60 * 60_000;

/**
 * Issue #260: the time an activity event happened, bounded on both sides.
 *
 * A device used to send no `ts` at all, so the server stamped `new Date()` and a whole batch of calls
 * was dated to the moment of the 5-minute flush. Now the agent sends the row's own time and this keeps
 * it — **except** when the device clock is ahead, which a child can arrange: one call dated a year in
 * the future pinned itself to the top of the parent's list and hid every real call behind it. It is also
 * bounded below at [ACTIVITY_MAX_AGE_MS] — **seven days, not the 90-day retention window** — because
 * retention deletes `ActivityEvent` by `ts`, so an older reported time acts as a deletion request rather
 * than as a timestamp. Between those two bounds the reported time is exact.
 */
function activityEventTs(ts: string | undefined, now: Date = new Date()): Date {
  if (!ts) return now;
  const parsed = new Date(ts);
  const millis = parsed.getTime();
  if (Number.isNaN(millis)) return now;
  const earliest = now.getTime() - ACTIVITY_MAX_AGE_MS;
  const latest = now.getTime() + ACTIVITY_CLOCK_SKEW_MS;
  return new Date(Math.min(Math.max(millis, earliest), latest));
}

/**
 * #1853: `app_usage` events older than `ACTIVITY_MAX_AGE_MS` (7 days) must be refused rather than
 * clamped to the 7-day floor — clamping shifts old minutes onto the bound's calendar day.
 * Events without `ts` default to receipt time (`now`) and remain in-bound.
 */
function isStaleAppUsageEvent(event: { ts?: string; type: string }, now: Date): boolean {
  if (event.type !== "app_usage" || !event.ts) return false;
  const millis = Date.parse(event.ts);
  if (Number.isNaN(millis)) return false;
  return millis < now.getTime() - ACTIVITY_MAX_AGE_MS;
}

/**
 * Roadmap 3.4: the installed-launchable-app inventory contract.
 *
 * The payload is an inventory only — package id, launcher label, system flag — never usage. The device
 * and the server share the same bounds so a buggy agent cannot enlarge the table: 500 apps,
 * 100-character labels, one row per package.
 *
 * Icons (Karim, 23 Nov: "the Apps tab lacks any app icons"): each row may carry the app's launcher icon
 * as a small base64 PNG or WebP (the agent renders it at 72 px). It is the app's public launcher icon,
 * not child content. The server checks the image signature and the size, stores it as a data URI, and the
 * parent reads it back as `iconUrl`. Optional on the wire, so an older agent still posts a valid report
 * and its rows draw the letter avatar.
 */
const INSTALLED_APPS_VERSION = 1;
const MAX_INSTALLED_APPS = 500;
const MAX_APP_LABEL_LENGTH = 100;
/** Android packages, and Apple bundle identifiers, which may hold a hyphen (#628). */
const APP_PACKAGE_ID = /^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$/;
/** About 9 KB of image per app; a 72 px WebP launcher icon is typically 2 to 4 KB. */
export const MAX_APP_ICON_BASE64 = 12_000;
/** 500 apps at the icon cap, plus labels: well inside this, and far above Fastify's 1 MiB default. */
const INSTALLED_APPS_BODY_LIMIT = 8 * 1024 * 1024;
const BASE64 = /^[A-Za-z0-9+/]+={0,2}$/;

/** `data:image/png;base64,…` or `data:image/webp;base64,…` when the bytes are one of those images, else null. */
export function appIconDataUri(base64: string | undefined): string | null {
  if (!base64 || base64.length > MAX_APP_ICON_BASE64 || base64.length % 4 !== 0 || !BASE64.test(base64)) return null;
  const head = Buffer.from(base64.slice(0, 24), "base64");
  const isPng = head.length >= 8 && head.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]));
  const isWebp = head.length >= 12 && head.toString("latin1", 0, 4) === "RIFF" && head.toString("latin1", 8, 12) === "WEBP";
  if (isPng) return `data:image/png;base64,${base64}`;
  if (isWebp) return `data:image/webp;base64,${base64}`;
  return null;
}

const InstalledAppSchema = z.object({
  packageId: z.string().trim().min(1).max(255).regex(APP_PACKAGE_ID),
  label: z.string().max(MAX_APP_LABEL_LENGTH),
  isSystem: z.boolean().default(false),
  /**
   * Issue #199 item 5: computed **on the phone** with `EssentialPackages.isEssential(packageId,
   * PackageFacts)`, because only the device knows the OS roles (dialer, HOME). Optional on the wire so
   * an older agent still posts a valid report; absent means "not reported", which the column stores as
   * null and the parent renders as it does today.
   *
   * Display only: the server never enforces with it, and a parent request cannot set it (this route is
   * device-only, `requireDeviceRole` + `requireOwnDevice`).
   */
  essential: z.boolean().optional(),
  /** Base64 PNG or WebP launcher icon. Anything that is not one of those, or too large, is dropped, not refused. */
  icon: z.string().max(MAX_APP_ICON_BASE64 * 2).optional(),
});

const InstalledAppsSchema = z.object({
  version: z.literal(INSTALLED_APPS_VERSION),
  apps: z.array(InstalledAppSchema).max(MAX_INSTALLED_APPS),
});

/** Trim labels, fall back to the package id, and keep the first occurrence of a package (dedupe). */
function normalizeInstalledApps(
  apps: Array<z.infer<typeof InstalledAppSchema>>,
): Array<{ packageId: string; label: string; isSystem: boolean; essential: boolean | null; icon?: string }> {
  const seen = new Map<string, { packageId: string; label: string; isSystem: boolean; essential: boolean | null; icon?: string }>();
  for (const app of apps) {
    if (seen.has(app.packageId)) continue;
    const icon = appIconDataUri(app.icon);
    seen.set(app.packageId, {
      packageId: app.packageId,
      label: app.label.trim() || app.packageId,
      isSystem: app.isSystem,
      // An older agent omits it: store null, which is "not reported", never "not essential".
      essential: app.essential ?? null,
      // Only a real PNG or WebP within the cap is kept; the row is stored either way.
      ...(icon ? { icon } : {}),
    });
  }
  return [...seen.values()];
}

type AuthedUser = { sub: string; familyId: string; role?: string; deviceId?: string; childId?: string };

/**
 * preHandler (after `requireFamily`): only a device JWT may pass — the refusal `GET /:id/commands`
 * sends inline (`device_role_required`), lifted out because the push-token route needs it as a
 * preHandler: `requireOwnDevice()` deliberately lets parent tokens through (family scoping is the
 * whole rule for a parent), so the role gate has to come from somewhere else.
 *
 * Plan 2.7 F2 (Claude, #329, 2026-10-23): telemetry, activity and the app inventory compose it too.
 * Data the child's phone reports must come from the phone — a parent token (any family role, any
 * permission) could otherwise forge the app list that feeds app blocking, the calls and texts in the
 * activity log, and the usage minutes. Do not drop it from those routes as redundant with
 * `requireOwnDevice()`, for the reason above.
 */
export async function requireDeviceRole(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  const user = req.user as { role?: string } | undefined;
  if (user?.role !== "device") {
    await reply.code(403).send({ error: "device_role_required", hint: "this route accepts only the device's own token" });
  }
}

/** Generate a 6-digit pairing code and store its payload with a 600 s TTL, retrying on SET NX collision. */
async function createPairingCode(payload: { childId: string; familyId: string }): Promise<{ code: string; expiresAt: string }> {
  for (let attempt = 0; attempt < PAIR_MAX_ATTEMPTS; attempt++) {
    const code = randomInt(0, 1_000_000).toString().padStart(6, "0");
    if (await setJsonNx(`pair:${code}`, payload, PAIR_TTL_SECONDS)) {
      return { code, expiresAt: new Date(Date.now() + PAIR_TTL_SECONDS * 1000).toISOString() };
    }
  }
  throw new Error("pairing_code_collision");
}

export async function deviceRoutes(app: FastifyInstance) {
  /**
   * Enroll a new device for a child of the authenticated family.
   * Issue #138: enrollment issues device credentials, so it sits inside the `devices` permission
   * surface (ADR-0014, amendment 2026-10-18) — the same gate as command and unpair. (The push-token
   * route is no longer parent-side at all: #319 made it device-only — see the route below.)
   * The response is sanitized: `internalSecret` (minted at pair/claim) and `pushToken` must never
   * leave the API through the parent-facing enrollment route.
   */
  app.post("/register", { preHandler: [requireParent, requirePermission("devices")] }, async (req, reply) => {
    const parsed = RegisterSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const child = await prisma.child.findUnique({
      where: { id: parsed.data.childId },
      include: { family: true },
    });
    if (!child || child.familyId !== user.familyId) {
      return reply.code(403).send({ error: "forbidden" });
    }
    const consent = await checkActiveConsent(child.id, child.family?.region);
    if (!consent.active) {
      return reply.code(428).send({
        error: consent.reason ?? "parental_consent_required",
        ...(consent.jurisdiction ? { jurisdiction: consent.jurisdiction } : {}),
      });
    }
    if (!(await mayConnectDevice(user.familyId))) return reply.code(402).send({ error: "plan_required" });
    const { childId, ...rest } = parsed.data;
    // Issue #790: this is the parent's own enrollment — no phone claimed anything, so there is nothing
    // to prove and `pairedAt` is set here rather than left null. A null would make the row invisible to
    // the parent that just created it and have `jobs/pendingDevices.ts` delete it half an hour later;
    // the e2e and probe suites register their devices through this route.
    const device = await prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${childId} FOR UPDATE`;
      return tx.device.create({ data: { childId, ...rest, pairedAt: new Date() } });
    });
    return reply.code(201).send({ device: sanitizeDevice(device) });
  });

  /**
   * Create a short-lived 6-digit pairing code binding a child to a future device claim.
   * Issue #138: a code is redeemed by the unauthenticated `/pair/claim` for a device JWT and a
   * per-device HMAC secret, so minting one is a `devices`-permission action (ADR-0014 amendment).
   */
  app.post("/pair", { preHandler: [requireParent, requirePermission("devices"), requireVerifiedEmailWhenRequired] }, async (req, reply) => {
    const parsed = PairSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const child = await prisma.child.findUnique({
      where: { id: parsed.data.childId },
      include: { family: true },
    });
    if (!child || child.familyId !== user.familyId) {
      return reply.code(403).send({ error: "forbidden" });
    }
    const consent = await checkActiveConsent(child.id, child.family?.region);
    if (!consent.active) {
      return reply.code(428).send({
        error: consent.reason ?? "parental_consent_required",
        ...(consent.jurisdiction ? { jurisdiction: consent.jurisdiction } : {}),
      });
    }
    // After the consent answer: a child who may not use OSRA yet must not lead a parent to a purchase.
    if (!(await mayConnectDevice(user.familyId))) return reply.code(402).send({ error: "plan_required" });
    const { code, expiresAt } = await createPairingCode({ childId: child.id, familyId: user.familyId });
    return reply.code(201).send({ code, expiresAt });
  });

  /**
   * Claim a pairing code (no auth: runs before any credentials exist). Plan 2.7, osra-security#3 PR 2:
   * the claim no longer mints anything. It records a pending claim that the parent's pairing screen shows
   * as "<device> wants to join as <child>: Allow / Deny", and answers with the claim id and a poll secret
   * that only this phone holds. The device row and its token are created by the poll, after Allow.
   */
  app.post("/pair/claim", { config: { rateLimit: PAIR_CLAIM_RATE_LIMIT } }, async (req, reply) => {
    const parsed = ClaimSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { code, platform, model, osVersion, deviceName, pushToken, deviceFingerprint, dataCleared, capabilities } = parsed.data;
    // ADR-0034 A2: the strict schema, the same one telemetry uses. A claim has nothing else to keep, so a
    // bad report refuses the claim rather than half-describing the phone.
    if (capabilities !== undefined) {
      const parsedCapabilities = parseCapabilities(capabilities, platform);
      if (!parsedCapabilities.ok) {
        return reply.code(400).send({
          error: "invalid_capabilities",
          fieldErrors: { capabilities: parsedCapabilities.issue },
        });
      }
    }
    const reserved = await reserveClaim(code, {
      platform,
      model,
      osVersion,
      deviceName,
      pushToken,
      ...(deviceFingerprint ? { deviceFingerprint } : {}),
      ...(dataCleared ? { dataCleared: true } : {}),
      ...(capabilities !== undefined
        ? { capabilities, capabilitiesReportedAt: new Date().toISOString() }
        : {}),
    });
    if (reserved.kind === "unknown") {
      // A metric, not a brake: counted from the logs to see guessing, never used to refuse pairing for
      // everyone. The code itself is not logged.
      req.log.warn({ metric: "pair_claim_failed" }, "pairing claim with an unknown or expired code");
      return reply.code(404).send({ error: "invalid_or_expired_code" });
    }
    if (reserved.kind === "pending_exists") {
      return reply.code(409).send({ error: "claim_pending" });
    }
    // Consent is checked here too, so a phone learns at once that pairing cannot finish; the poll checks
    // it again, because consent can be withdrawn while the parent decides. A refused claim is released, so
    // the parent is never offered Allow for a phone already told no, and the code is free again.
    const consentCheck = await checkActiveConsent(reserved.record.childId);
    if (!consentCheck.active) {
      await releaseClaim(reserved.record);
      return reply.code(428).send({ error: consentCheck.reason ?? "parental_consent_required" });
    }
    return reply.code(202).send({ claimId: reserved.claimId, pollSecret: reserved.pollSecret, expiresAt: reserved.expiresAt });
  });

  /**
   * The parent's pairing screen polls this while it shows the code. `waiting` until a phone claims it,
   * then `pending` with what the phone says it is, then `approved`, `denied` or `paired`. A code from
   * another family answers 404, exactly like a code that does not exist.
   */
  app.get("/pair/:code/claim", { preHandler: [requireParent, requirePermission("devices")] }, async (req, reply) => {
    const { code } = req.params as { code: string };
    const normalized = normalizeDigits(code);
    if (normalized === null || !/^\d{6}$/.test(normalized)) return reply.code(404).send({ error: "invalid_or_expired_code" });
    const user = req.user as AuthedUser;
    const { codeLive, familyId, claim } = await readClaimForCode(normalized);
    if (familyId !== user.familyId || (!codeLive && !claim)) {
      return reply.code(404).send({ error: "invalid_or_expired_code" });
    }
    if (!claim) return { status: "waiting" };
    return {
      status: claim.status,
      claimId: claim.claimId,
      platform: claim.platform,
      model: claim.model,
      deviceName: claim.deviceName ?? null,
      osVersion: claim.osVersion,
      ...(claim.dataCleared ? { dataCleared: true } : {}),
      ...(claim.deviceId ? { deviceId: claim.deviceId } : {}),
    };
  });

  /** Allow or Deny a pending claim: the parent's decision, from the screen that is showing the code. */
  for (const [action, decision] of [["approve", "approved"], ["deny", "denied"]] as const) {
    // ADR-0051 §4: Allow needs verified mail on a required account; Deny (the safe direction) never does.
    const decisionGuards = action === "approve" ? [requireParent, requirePermission("devices"), requireVerifiedEmailWhenRequired] : [requireParent, requirePermission("devices")];
    app.post(`/pair/claims/:claimId/${action}`, { preHandler: decisionGuards }, async (req, reply) => {
      const { claimId } = req.params as { claimId: string };
      const user = req.user as AuthedUser;
      const current = await readClaim(claimId);
      if (!current || current.record.familyId !== user.familyId) {
        return reply.code(404).send({ error: "claim_not_found" });
      }
      // Asked again: the plan may have ended since the code was made. The phone keeps waiting, and Deny always works.
      if (action === "approve" && !(await mayConnectDevice(user.familyId))) {
        return reply.code(402).send({ error: "plan_required" });
      }
      if (!(await decideClaim(current, decision, user.sub))) {
        return reply.code(409).send({ error: "claim_not_pending", status: current.record.status });
      }
      // The family's record of who let which phone in, or refused it. The decision already stands, so a
      // failed write is logged as a metric rather than turning a completed Allow into an error.
      const { record } = current;
      try {
        await prisma.pairingDecision.create({
          data: {
            familyId: record.familyId,
            childId: record.childId,
            parentId: user.sub,
            claimId: record.claimId,
            decision,
            platform: record.platform,
            model: record.deviceName ?? record.model,
          },
        });
      } catch (err) {
        req.log.error({ err, metric: "pairing_decision_not_recorded" }, "pairing decision not recorded");
      }
      // Issue #81: a phone whose OSRA data was cleared (`pm clear` despite device admin) is being paired
      // again. The wipe itself cannot be reported (it takes the phone's credentials with it); this records
      // it as a distinct tamper reason, once per claim, instead of leaving the parent with only "silent".
      if (decision === "approved" && record.dataCleared) {
        try {
          await raiseAlertOnce({
            childId: record.childId,
            familyId: record.familyId,
            severity: "warning",
            category: "tamper",
            title: "OSRA's data was cleared on a phone",
            body: `${record.deviceName ?? record.model} was paired again after OSRA's data on it was cleared. Its protection was off until now.`,
            bodyKey: "alertBodyDataCleared",
            params: { model: record.deviceName ?? record.model },
            metadata: { type: "agent_data_cleared" },
            dedupeKey: `agent_data_cleared|${record.claimId}`,
          });
        } catch (err) {
          req.log.error({ err, metric: "data_cleared_alert_not_recorded" }, "data-cleared alert not recorded");
        }
      }
      return { status: decision };
    });
  }

  /**
   * The claiming phone polls with its secret. Pending: 202. Denied: 410. Approved: the device row and its
   * token are created now, and the answer is the body `/pair/claim` used to return (201), exactly once.
   * An unknown claim and a wrong secret are the same 404.
   */
  app.post("/pair/claims/:claimId/poll", { config: { rateLimit: PAIR_POLL_RATE_LIMIT } }, async (req, reply) => {
    const { claimId } = req.params as { claimId: string };
    const parsed = PollSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const current = await readClaim(claimId);
    if (!current) return reply.code(404).send({ error: "claim_not_found" });
    if (!pollSecretMatches(parsed.data.pollSecret, current.record.pollSecretHash)) {
      await recordPollMiss(current.record);
      return reply.code(404).send({ error: "claim_not_found" });
    }
    const record = current.record;
    if (record.status === "pending") return reply.code(202).send({ status: "pending" });
    if (record.status === "denied") return reply.code(410).send({ error: "claim_denied" });
    if (record.status !== "approved" || !(await takeApprovedClaim(current))) {
      // `paired`: this claim already produced its device. A token is handed out once.
      return reply.code(404).send({ error: "claim_not_found" });
    }
    const consentCheck = await checkActiveConsent(record.childId);
    if (!consentCheck.active) {
      return reply.code(428).send({ error: consentCheck.reason ?? "parental_consent_required" });
    }
    // NOTE: the Device table is child-scoped (no familyId column); familyId from the claim record is
    // used for the JWT claims and response only — never sourced from the client.
    // Handoff item 5: each device gets its OWN internal HMAC secret, so the global INTERNAL_HMAC_SECRET
    // is never shipped to devices (it remains the ai-engine key).
    const internalSecret = randomBytes(32).toString("hex");
    // Issue #790: the row is PENDING — `status: "offline"` and `pairedAt` left null, on purpose.
    // Everything else the claim reported is written here (the phone's model, its capability report, its
    // push token), because the row is the identity the phone will use. But a phone that has not yet made
    // one request this API accepted has not proved it holds the secret minted below, and the client that
    // cannot prove it has no way to ask the server to remove its own row — so it stays offline and
    // invisible to the parent until `middleware/pairedAt.ts` clears pending on its first accepted
    // request. `jobs/pendingDevices.ts` removes it if that never comes.
    // ADR-0060 decision 2 (#1683): the build the claim's report named becomes the device's build and its first
    // history row, so a freshly paired device is never "unknown". Read through the same strict parser as at
    // claim time; a claim without a report (an older client) leaves both empty until its first request.
    const claimedReport =
      record.capabilities !== undefined ? parseCapabilities(record.capabilities, record.platform) : null;
    const firstBuild = claimedReport?.ok ? claimedReport.value.client : null;
    const claimReportedAt = new Date(record.capabilitiesReportedAt ?? Date.now());
    const device = await prisma.device.create({
      data: {
        ...(firstBuild
          ? {
              clientApp: firstBuild.app,
              clientVersion: firstBuild.version,
              clientBuild: firstBuild.build,
              clientFlavour: firstBuild.flavour,
              clientBuilds: {
                create: {
                  app: firstBuild.app,
                  version: firstBuild.version,
                  build: firstBuild.build,
                  flavour: firstBuild.flavour,
                  osVersion: record.osVersion,
                },
              },
            }
          : {}),
        platform: record.platform as z.infer<typeof PLATFORM>,
        model: record.deviceName ?? record.model,
        osVersion: record.osVersion,
        ...(record.pushToken ? { pushToken: record.pushToken } : {}),
        ...(record.deviceFingerprint ? { deviceFingerprint: record.deviceFingerprint } : {}),
        childId: record.childId,
        status: "offline",
        pairedAt: null,
        lastSeen: new Date(),
        // Stored under VAULT_KEY like the parent's TOTP secret (ADR-0014): a read of the Device table, a snapshot or a
        // backup does not hand out every phone's signing key. The phone gets the raw key once, below.
        internalSecret: encryptSecret(internalSecret),
        // ADR-0034: the report the phone sent with its claim, and the time the server received it.
        ...(record.capabilities !== undefined
          ? { capabilities: record.capabilities as Prisma.InputJsonValue, capabilitiesReportedAt: claimReportedAt }
          : {}),
        ...(claimedReport?.ok ? childAccountSinceUpdate(claimedReport.value, null, claimReportedAt) : {}),
      },
    });
    await markPaired(record, device.id);
    const token = app.jwt.sign(
      { sub: device.id, deviceId: device.id, childId: record.childId, familyId: record.familyId, role: "device" },
      { expiresIn: DEVICE_TOKEN_TTL_SECONDS },
    );
    // #602: the child's own phone shows the child's name on its status screen instead of an id. The name the
    // parent typed, for the child this claim was approved for; null when it cannot be read.
    const child = await prisma.child.findUnique({ where: { id: record.childId }, select: { displayName: true } });
    // The phone gets its key once, as `hmacSecret`; the stored (encrypted) column and fingerprint are not echoed back.
    const { internalSecret: _stored, deviceFingerprint: _fp, updateChannel: _updateChannel, legacyFullSeenAt: _legacy, childAccountSince: _accountSince, ...shownDevice } = device;
    return reply.code(201).send({
      device: shownDevice,
      token,
      childId: record.childId,
      familyId: record.familyId,
      childName: child?.displayName ?? null,
      hmacSecret: internalSecret,
    });
  });

  /** List all devices belonging to the authenticated family's children. */
  app.get("/", { preHandler: requireParent }, async (req) => {
    const user = req.user as AuthedUser;
    const devices = await prisma.device.findMany({
      // Issue #790: a pending device is not the family's device yet. It is created by an approved claim
      // and proves itself with its first accepted request; until then a row that cannot be shown working
      // must not be shown at all (the parent's app draws this list as "phones"). `jobs/pendingDevices.ts`
      // collects the ones that never answer.
      where: { child: { familyId: user.familyId }, pairedAt: { not: null } },
      include: { child: CHILD_REF, pinOpening: true },
      orderBy: { lastSeen: "desc" },
    });
    // ADR-0034 decision 3: each device carries its "Phone setup" projection. `stale` is the server's
    // judgement (A4) and `not_supported` is recomputed from the build table (A1), so the screen cannot be
    // talked into greying out a fault by a modified agent.
    const previews = await messagePreviewStatuses(devices);
    return {
      devices: devices.map((d) => ({
        ...sanitizeDevice(d),
        setup: setupFor(d),
        ...(previews.has(d.id) ? { messagePreviews: previews.get(d.id) } : {}),
      })),
    };
  });

  /**
   * #1419: the parent removed protection on this phone with the PIN, and the phone says so.
   *
   * Device-authenticated, own device only, same preHandlers as telemetry. Only `parent_pin` is accepted:
   * anything else would be an unauthorised removal wearing an authorised label, and that stays a tamper
   * alert. The record suppresses the setup-incomplete reminder (Device Admin is a required grant and its
   * absence is the point), and takes the phone off the online list at once.
   */
  app.post("/:id/protection-removed", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const { id } = req.params as { id: string };
    const parsed = z
      .object({
        reason: z.literal("parent_pin"),
        at: z.string().datetime(),
      })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as { device?: { childId?: string; pairedAt?: Date | null } }).device;
    // osra-security#112 (Codex, Ahmed): bind the report to the enrollment that could have produced it.
    // A re-pair is a NEW Device row and `pairedAt` is its anchor, so a report queued under an older
    // pairing arrives (under the new credentials) with an instant before that anchor: refuse it rather
    // than let it silence the new enrollment's setup notice. Strict on purpose — a phone whose clock
    // was behind at pairing can have a genuine removal refused; it keeps the local state and only the
    // notice may fire. A pending row has no anchor (`pairedAt` null); the child's enrollment key is the
    // control there.
    const pairedAt = device?.pairedAt ?? null;
    if (pairedAt && new Date(parsed.data.at).getTime() < pairedAt.getTime()) {
      return reply.code(400).send({ error: "protection_removal_before_pairing" });
    }
    if (device?.childId && !(await assertProcessingAllowed(device.childId, reply))) return;
    await prisma.device.update({
      where: { id },
      data: {
        protectionRemovedAt: new Date(parsed.data.at),
        protectionRemovedReason: "parent_pin",
        status: "offline",
      },
    });
    await prisma.pinOpening.deleteMany({ where: { deviceId: id } });
    await prisma.computerZone.deleteMany({ where: { deviceId: id } });
    await prisma.computerUpdate.deleteMany({ where: { deviceId: id } });
    return reply.code(204).send();
  });

  /**
   * #2024: the phone tells that it was opened with the parent PIN (`recordPinUnlock`). It sends this before it asks for
   * commands and runs no Lock until it is answered: 204 also for a repeat. On 400 or 404 it drops the report for good.
   */
  app.post("/:id/pin-unlock", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const parsed = PinUnlockSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as { device: PinUnlockDevice }).device;
    if (!(await assertProcessingAllowed(device.childId, reply))) return;
    await recordPinUnlock(device, parsed.data);
    return reply.code(204).send();
  });

  /**
   * #2248: the time chosen with the PIN is over (`recordPinRelock`). `id` is that of the `pin-unlock` report, which the
   * phone sends first. 204 also for a repeat and for an opening that no longer counts.
   */
  app.post("/:id/pin-relock", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const parsed = PinRelockSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as { device: PinUnlockDevice }).device;
    if (!(await assertProcessingAllowed(device.childId, reply))) return;
    await recordPinRelock(device, parsed.data);
    return reply.code(204).send();
  });

  /**
   * #624: a Windows computer is about to replace OSRA Kids (`lib/computerUpdate.ts`). It begins only after a 204, which
   * also answers a repeat. Any other answer, or none, means no update now. 409: this id was confirmed already.
   */
  app.post("/:id/update-start", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const parsed = UpdateStartSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as { device: UpdatingDevice }).device;
    if (device.platform !== "windows") return reply.code(409).send({ error: "not_a_windows_computer" });
    // With protection off nothing is stored and nobody is told, but the computer still gets its new version.
    if (!(await checkActiveConsent(device.childId)).active) return reply.code(204).send();
    if ((await registerUpdateStart(device, parsed.data)) === "ended") return reply.code(409).send({ error: "update_already_confirmed" });
    return reply.code(204).send();
  });

  /**
   * #624: the version that runs after that update, the new one or the old one, says that its service runs and its web
   * filter answers. 204 also for a repeat and for an earlier try. No consent check: it stores nothing about the child,
   * and a refusal would leave the parents with an alert that nothing can close.
   */
  app.post("/:id/update-confirmed", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const parsed = UpdateConfirmSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    await confirmUpdate((req as unknown as { device: UpdatingDevice & { child: { familyId: string } } }).device, parsed.data.updateId);
    return reply.code(204).send();
  });

  /** Return one device with its latest telemetry payload merged in. */
  // NOTE: there is no telemetry table in the schema; agents POST to /:id/telemetry and the
  // latest payload is kept in Redis under `device:<id>:telemetry`, merged into this response.
  app.get("/:id", { preHandler: requireFamily({ model: "device", hidePending: true }) }, async (req, reply) => {
    const user = req.user as AuthedUser;
    const { id } = req.params as { id: string };
    if (user.role === "device" && user.deviceId !== id) {
      return reply.code(403).send({ error: "forbidden" });
    }
    const device = (req as unknown as { device: { id: string } }).device;
    const stored = await getJson(`device:${device.id}:telemetry`);
    // ADR-0014 amendment, decision 2. `TelemetrySchema` is `.passthrough()`, so the stored blob keeps
    // whatever an agent sent; this read returns only the schema's named fields plus `receivedAt`, for
    // every reader. `urls` is browsing content, so a guardian without `social` doesn't get it either.
    const perms = await guardianPermissions(req);
    const withholdUrls = perms !== null && !perms.includes("social");
    const telemetry =
      stored && typeof stored === "object"
        ? Object.fromEntries(
            Object.entries(stored as Record<string, unknown>).filter(
              ([key]) => TELEMETRY_READ_FIELDS.has(key) && !(withholdUrls && key === "urls"),
            ),
          )
        : stored;
    // ADR-0034 decision 3: the same setup projection as the list, on the device the parent opened.
    const storedDevice = await prisma.device.findUnique({ where: { id: device.id }, select: { capabilities: true, capabilitiesReportedAt: true, childAccountSince: true } });
    const setup = setupFor(storedDevice ?? { capabilities: null, capabilitiesReportedAt: null });
    const sanitized = sanitizeDevice(device);
    if (user.role === "device" && "displayName" in sanitized) {
      const { displayName: _hiddenFromChild, ...forChild } = sanitized as Record<string, unknown>;
      return { device: forChild, telemetry, setup };
    }
    return { device: sanitized, telemetry, setup };
  });

  /**
   * #1574: Set or clear the parent-chosen display label for an enrolled device in the family.
   * Family-scoped and gated on the `devices` permission; pending devices answer 404.
   * Passing `{ displayName: null }` resets to the hardware `model`.
   */
  const RenameDeviceSchema = z.object({ displayName: z.string().nullable() }).strict();

  app.patch(
    "/:id",
    { preHandler: [requireParent, requirePermission("devices"), requireFamily({ model: "device", hidePending: true })] },
    async (req, reply) => {
      const parsed = RenameDeviceSchema.safeParse(req.body);
      if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
      const { id } = req.params as { id: string };
      const target = (req as unknown as { device: { id: string; model?: string | null } }).device;
      const checked = validateDeviceDisplayName(parsed.data.displayName, target?.model ?? null);
      if (!checked.ok) {
        return reply.code(400).send({ error: `invalid_display_name_${checked.code}` });
      }
      const updated = await prisma.device.update({
        where: { id },
        data: { displayName: checked.value },
      });
      return sanitizeDevice(updated);
    },
  );

  /**
   * #1133: the answer to "the time zone on this computer was changed". Every parent who may change this child's rules
   * may answer. `zone` is the one the question was about: when the computer says another one by now, this answers 409
   * and that zone asks its own question.
   */
  const ComputerZoneAnswerSchema = z.object({ answer: z.enum(["use", "keep"]), zone: z.string().max(64) }).strict();

  app.post(
    "/:id/time-zone-answer",
    { preHandler: [requireParent, requirePermission("rules"), requireFamily({ model: "device", hidePending: true })] },
    async (req, reply) => {
      const parsed = ComputerZoneAnswerSchema.safeParse(req.body);
      if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
      const device = (req as unknown as { device: ZoneDevice & { child: { familyId: string } } }).device;
      const outcome = await answerComputerZone(
        device,
        { id: (req.user as AuthedUser).sub, name: await actingAdultName(req) },
        parsed.data.answer,
        parsed.data.zone,
      );
      return outcome.ok ? { follows: outcome.follows } : reply.code(409).send({ error: "computer_zone_changed" });
    },
  );

  /**
   * Roadmap 3.4: the parent-facing view of a device's installed-launchable-app inventory, used by
   * the Rules editor picker. It is family-scoped like every device route, and it names the `rules`
   * permission because the payload is exactly what a parent needs to shape an app rule (a co-parent
   * admitted only for `alerts` has no business enumerating the child's apps). Reads elsewhere are
   * family-scoped; this one is also permission-gated on purpose — the inventory is more revealing
   * than device metadata, and gating it cannot break a legitimate rules editor.
   *
   * `version` is the contract version (1), not the per-device report version: an old report still
   * answers with the shape a current parent app understands. `reportedAt` is null until the agent
   * has checked in once.
   */
  app.get("/:id/apps", { preHandler: [requireParent, requirePermission("rules"), requireFamily({ model: "device", hidePending: true })] }, async (req) => {
    const { id } = req.params as { id: string };
    const device = (req as unknown as { device: { appsReportedAt?: Date | null } }).device;
    const apps = await prisma.deviceApp.findMany({
      where: { deviceId: id },
      select: { packageId: true, label: true, isSystem: true, essential: true, icon: true },
      orderBy: [{ label: "asc" }, { packageId: "asc" }],
    });
    return {
      deviceId: id,
      version: INSTALLED_APPS_VERSION,
      reportedAt: device?.appsReportedAt ? new Date(device.appsReportedAt).toISOString() : null,
      count: apps.length,
      // The stored icon is already a data URI; the parent reads it as `iconUrl` (null draws the letter avatar).
      apps: apps.map(({ icon, ...app }) => ({ ...app, iconUrl: icon ?? null })),
    };
  });

  /**
   * Roadmap 3.4: replace a device's installed-launchable-app inventory.
   *
   * Agent write composed exactly like `/telemetry` and `/activity`: `requireFamily` proves the
   * device belongs to the caller's family and `requireOwnDevice` proves the caller *is* that device,
   * so device A cannot write sibling B; `requireDeviceRole` refuses every parent token (plan 2.7 F2). Device-JWT auth, not the
   * `/internal` HMAC contract — this is an agent surface route, and the HMAC helper is for service
   * and alert writes. Consent withdrawal stops the upload (`assertProcessingAllowed`, 428).
   *
   * The write is a replace, not a merge: a package uninstalled on the phone disappears, and an empty
   * list clears the inventory. That is the honest model for "what is installed now"; a merge would
   * accumulate ghosts forever.
   */
  app.post("/:id/apps", { bodyLimit: INSTALLED_APPS_BODY_LIMIT, onRequest: deviceLargeBodyGate(INSTALLED_APPS_BODY_LIMIT), preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const { id } = req.params as { id: string };
    const parsed = InstalledAppsSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as { device: { id: string; childId: string; protectionRemovedAt?: Date | null } }).device;
    if (device?.childId && !(await assertProcessingAllowed(device.childId, reply))) return;

    if (await isPaused({ childId: device.childId })) {
      await touchLastSeen(device);
      return reply.code(202).send({ accepted: true, count: parsed.data.apps.length, version: parsed.data.version });
    }
    const apps = normalizeInstalledApps(parsed.data.apps);
    const reportedAt = new Date();
    // osra-security#115: timestamp/inventory update never writes `status`; the online transition is
    // strictly conditional on `protectionRemovedAt: null` at write time inside the same transaction.
    const ops: Prisma.PrismaPromise<unknown>[] = [
      prisma.deviceApp.deleteMany({ where: { deviceId: id } }),
      prisma.device.update({
        where: { id },
        data: {
          lastSeen: reportedAt,
          appsReportedAt: reportedAt,
          appsVersion: parsed.data.version,
        },
      }),
      // osra-security#115: gate status -> "online" on `protectionRemovedAt: null` at write time
      // inside the same transaction rather than trusting the earlier request snapshot.
      prisma.device.updateMany({
        where: { id, protectionRemovedAt: null },
        data: { status: "online" },
      }),
    ];
    if (apps.length > 0) {
      ops.splice(1, 0, prisma.deviceApp.createMany({ data: apps.map((app) => ({ deviceId: id, ...app })) }));
    }
    await prisma.$transaction(ops);
    return reply.code(202).send({ accepted: true, count: apps.length, version: parsed.data.version });
  });

  /** Publish a lock/unlock/ring/sos_clear command to the device's Redis command channel and queue. */
  // #790: `hidePending` — a device that has never answered a request is not a phone a parent can
  // command; its row answers 404 until the agent's own first accepted request clears pending.
  app.post("/:id/command", { preHandler: [requireParent, requirePermission("devices"), requireFamily({ model: "device", hidePending: true })] }, async (req, reply) => {
    const parsed = CommandSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { id } = req.params as { id: string };
    const user = req.user as AuthedUser & { sub: string };
    const device = (req as unknown as {
      device: {
        id: string;
        childId: string;
        locationGrant?: string | null;
        locationGrantReportedAt?: Date | string | null;
        capabilities?: unknown;
        capabilitiesReportedAt?: Date | string | null;
      };
    }).device;
    // ADR-0008 §2c: enforcement commands need active consent; safe-direction commands
    // (unlock, resume, sos_clear) must always remain available to the parent.
    if (!SAFE_DIRECTION_COMMANDS.has(parsed.data.command)) {
      if (device?.childId && !(await assertProcessingAllowed(device.childId, reply))) return;
    }
    // #2024: refused without a row, because a lock in the list would look like one to release.
    if (HELD_COMMANDS.has(parsed.data.command) && device?.childId && (await isPaused({ childId: device.childId }))) {
      return reply.code(409).send({ error: "service_paused" });
    }
    // Issue #221 (D1): a `locate_now` the last telemetry says the phone cannot answer is not queued
    // for a WorkManager tick it would miss. It is recorded `failed` at once with the same reason
    // vocabulary the agent acks (#132), and the device is not woken: no round trip is attempted.
    // The report must also be FRESH: refusing on a stale grant tells a parent to fix something the
    // child already fixed, so an old or undated report queues and lets the phone answer.
    if (parsed.data.command === "locate_now") {
      const reason = locateNowRefusal(device?.locationGrant, device?.locationGrantReportedAt);
      if (reason) {
        const failed = await enqueueFailedDeviceCommand(id, "locate_now", reason, { requestedBy: user.sub });
        return { published: false, status: "failed", reason, ...failed };
      }
    }
    // ADR-0034 decision 3 (PR 1a): the capability report generalises the refusal above to every command
    // whose effect is one of the report's features. A feature the build cannot do is refused at once whatever
    // the report's age (A1); a fresh `unavailable` is refused with the feature's own reason; `degraded`
    // and anything stale are queued, so the phone answers and the server never contradicts it.
    const capabilityReason = commandRefusal(
      { capabilities: device?.capabilities ?? null, capabilitiesReportedAt: device?.capabilitiesReportedAt ?? null },
      parsed.data.command,
    );
    if (capabilityReason) {
      const failed = await enqueueFailedDeviceCommand(id, parsed.data.command, capabilityReason.reason, {
        requestedBy: user.sub,
      });
      return { published: false, status: "failed", reason: capabilityReason.reason, ...failed };
    }
    // Phase 2b: the command is a durable row; the response carries its id so the parent app can
    // poll /commands/history for delivered / acked / failed instead of guessing.
    // C-04 (#1179): a client-sent `byName` is never trusted; attributed commands carry the server's own.
    const byName = ATTRIBUTED_COMMANDS.has(parsed.data.command) ? await actingAdultName(req) : undefined;
    const payload = withByName(parsed.data.payload ?? {}, byName);
    const message = await enqueueDeviceCommand(id, parsed.data.command, payload, { requestedBy: user.sub });
    return { published: true, status: "pending", ...message };
  });

  /**
   * #1108 / #894: "Reset child's PIN". A parent who forgot the OSRA PIN on a child's phone types a new one here;
   * nobody can read the old one, in this API or anywhere (threat model #894, Ahmed's R3 ruling on #1108).
   *
   * - Its own route, not `CommandSchema`: a parent supplies a PIN, never a payload. The API derives the hash.
   * - Order matters. The device check comes before anything is hashed or stored, so a phone that cannot take
   *   the command never has a row (`resetPinRefusal`). Then re-auth (password, plus a fresh code when MFA is
   *   on): the parent phone's own lock is not enough, because children often know it. A failed re-auth writes
   *   nothing and never touches the child phone's own PIN lockout.
   * - An account whose password or second factor changed in the last 24 hours is refused, and every parent is
   *   told. It is checked only after re-auth, so a wrong password learns nothing about the account.
   * - The PIN lives only in this handler's memory. Its hash lives in one 15-minute row (`enqueueResetPin`) and
   *   never in a response, the history, pub/sub, a push or a log.
   * - Every parent gets a `device_pin_reset` alert, the sender included, that no setting can silence.
   */
  app.post(
    "/:id/reset-pin",
    {
      preHandler: [requireParent, requirePermission("devices"), requireFamily({ model: "device", hidePending: true })],
      config: { rateLimit: AUTH_RATE_LIMIT },
    },
    async (req, reply) => {
      const parsed = ResetPinSchema.safeParse(req.body);
      // The zod error is not echoed: its issues can quote the value, and the value here is a PIN or a password.
      if (!parsed.success) return reply.code(400).send({ error: "invalid_body" });
      const { id } = req.params as { id: string };
      const user = req.user as AuthedUser & { sub: string };
      const device = (req as unknown as {
        device: {
          id: string;
          childId: string;
          platform: string;
          model?: string | null;
          pairedAt: Date | string | null;
          capabilities?: unknown;
          capabilitiesReportedAt?: Date | string | null;
          child?: { familyId?: string };
        };
      }).device;
      const unsupported = resetPinRefusal({
        platform: device.platform,
        pairedAt: device.pairedAt,
        capabilities: device.capabilities ?? null,
        capabilitiesReportedAt: device.capabilitiesReportedAt ?? null,
      });
      if (unsupported) return reply.code(409).send({ error: unsupported });
      const weak = parentPinRefusalCode(parsed.data.pin);
      if (weak) return reply.code(400).send({ error: weak });
      // A new PIN keeps protection on, so it needs active consent like `lock`.
      if (!(await assertProcessingAllowed(device.childId, reply))) return;
      const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
      if (!parent) return reply.code(404).send({ error: "parent_not_found" });
      const reauth = await checkReauth(parent, { password: parsed.data.password, mfaCode: parsed.data.mfaCode });
      if (reauth) return reply.code(401).send({ error: reauth });

      const familyId = device.child?.familyId ?? user.familyId;
      const who = parent.displayName?.trim() || "A parent";
      const phone = device.model?.trim() || "a phone";
      const alertBase = { childId: device.childId, familyId, deviceId: id, severity: "warning" as const, category: "device_pin_reset" };

      const waitUntil = recentSecurityChange(parent.lastSecurityChangeAt);
      if (waitUntil) {
        try {
          await raiseAlertOnce({
            ...alertBase,
            title: "PIN reset refused",
            body: `${who} tried to reset the PIN on ${phone}. OSRA refused because the password or sign-in codes on that account changed in the last 24 hours.`,
            bodyKey: "alertBodyDevicePinResetRefused",
            params: { who, device: phone },
            metadata: { type: "device_pin_reset_refused", requestedBy: user.sub },
            // One notice per phone and account change: repeated tries say nothing new.
            dedupeKey: `pin_reset_refused|${user.sub}|${parent.lastSecurityChangeAt!.toISOString()}`,
          });
        } catch (err) {
          req.log.error({ err, metric: "pin_reset_alert_not_recorded" }, "refused PIN reset alert not recorded");
        }
        return reply.code(409).send({ error: "recent_account_change", retryAt: waitUntil.toISOString() });
      }

      const queued = await enqueueResetPin(id, await hashParentPin(parsed.data.pin), { requestedBy: user.sub });
      if (!queued.ok) {
        if (queued.error === "device_not_paired") return reply.code(409).send({ error: queued.error });
        reply.header("retry-after", String(queued.retryAfterSeconds));
        return reply.code(429).send({ error: queued.error, retryAfterSeconds: queued.retryAfterSeconds });
      }
      try {
        await raiseAlertOnce({
          ...alertBase,
          title: "PIN reset sent",
          body: `${who} sent a new PIN to ${phone}. The old PIN stops working when the phone receives it.`,
          bodyKey: "alertBodyDevicePinReset",
          params: { who, device: phone },
          metadata: { type: "device_pin_reset", requestedBy: user.sub, commandId: queued.message.id },
          dedupeKey: `pin_reset|${queued.message.id}`,
        });
      } catch (err) {
        // The command has committed; failing the request would make the parent send a second one.
        req.log.error({ err, metric: "pin_reset_alert_not_recorded" }, "PIN reset alert not recorded");
      }
      return reply.code(202).send({ command: { id: queued.message.id, status: "pending", expiresAt: queued.message.expiresAt } });
    },
  );
  /**
   * Agent drain (Phase 2b). Device JWT only — a parent token used to be able to consume the queue
   * (probe note B11); parents read `/commands/history` instead. `?ack=1` declares an ack-capable
   * agent: its delivered-but-unacked commands are re-offered after 120 s, up to 3 attempts.
   * Shape is unchanged for existing agents: an array of `{type, payload, ...}`.
   *
   * Issue #353 (5.8): the `X-Poll-After` header tells the agent when to poll next — 600 s when this
   * server can wake the device by push, 60 s when it cannot — and a poll refreshes a stale `lastSeen`.
   *
   * #760 device row: `?peek=1` returns pending rows without claiming them, so the notification service
   * extension can look for a `ring` before it commits AlarmKit. A peek still counts as a poll, so the
   * cadence headers and last-seen refresh behave the same way.
   *
   * #2354: `?wait=1` from a computer lets a question with nothing to fetch wait (`lib/commandWait.ts`). The answer
   * carries `X-Command-Wait`: `again` = ask once more now, `off` = after `X-Poll-After`. No header, from an older
   * server or with any other status, means `off` too.
   */
  app.get("/:id/commands", { preHandler: requireFamily({ model: "device" }) }, async (req, reply) => {
    const { id } = req.params as { id: string };
    const user = req.user as { role?: string; deviceId?: string; sub?: string };
    if (user.role !== "device") return reply.code(403).send({ error: "device_role_required", hint: "parents: GET /v1/devices/:id/commands/history" });
    if ((user.deviceId ?? user.sub) !== id) return reply.code(403).send({ error: "forbidden" });
    // ADR-0008 §2b: an agent polling for commands learns from a 428 that monitoring is paused. The same answer
    // carries the parent's waiting safe commands (Unlock and the like), so no phone stays locked. `?release=1` says
    // that this build runs them from there. Without it they stay waiting: an older build would throw them away.
    const device = (req as unknown as { device: PolledDevice & { childId: string; updateChannel: string | null; pairedAt: Date | null } }).device;
    const peek = (req.query as { peek?: string })?.peek === "1";
    const runsReleases = (req.query as { release?: string })?.release === "1";
    const waiting = async () => {
      if (peek) return { releaseCommands: await peekReleaseCommands(id) };
      return runsReleases ? { releaseCommands: await claimReleaseCommands(id) } : {};
    };
    // It listens before consent and queue are read, so a change in between ends the wait. It waits after them.
    const asksToWait = !peek && (req.query as { wait?: string })?.wait === "1" && mayWait(device);
    const wait = asksToWait ? await commandWaits.open(id) : null;
    // Sent, failed or hung up: the place is free again.
    if (wait) {
      if (reply.raw.destroyed) wait.close();
      else reply.raw.once("close", () => wait.close());
    }
    if (device?.childId && !(await assertDeviceReadAllowed(device.childId, reply, waiting))) return;
    // ADR-0047: lazy timeout even with JOBS_ENABLED=0; completion itself is never inferred from this poll.
    if (device) {
      await evaluateDeviceSetupIncomplete(device as unknown as SetupTransitionDevice, new Date())
        .catch((err) => req.log.warn({ err, deviceId: id }, "device setup timeout evaluation failed (command poll)"));
    }
    if (device?.childId) await settle(id, device.childId);
    const ack = (req.query as { ack?: string })?.ack;
    const ackCapable = ack === "1";
    const commands = peek
      ? await peekPendingCommands(id)
      : await claimPendingCommands(id, { ackCapable, bonusAckCapable: ack === "bonus_time" });
    if (!peek && commands.length > 0) {
      // #1305 item 27: status-only fetch logging (no payloads, reset codes, or PII) and
      // best-effort `command_delivered` family event so parent apps move off "Pending" right away.
      console.info(
        `[commands] fetch device=${id} count=${commands.length} ackCapable=${ackCapable} types=${commands.map((c) => c.type).join(",")}`,
      );
      const familyId =
        (device as unknown as { child?: { familyId?: string } })?.child?.familyId ??
        (user as { familyId?: string }).familyId;
      if (familyId) {
        void publishFamilyEvent(familyId, {
          type: "command_delivered",
          payload: {
            deviceId: id,
            count: commands.length,
            commandIds: commands.map((c) => c.id),
            ...(device?.childId ? { childId: device.childId } : {}),
          },
        }).catch((err) => {
          const errorKind = err instanceof Error && err.name ? err.name : "Error";
          req.log.warn({ familyId, deviceId: id, errorKind }, "command_delivered publish failed");
        });
      }
    }
    reply.header(POLL_AFTER_HEADER, String(pollAfterSeconds(device)));
    // #383: a wake that failed with a dead token cleared the row; say so, so the phone re-uploads the
    // token it still holds instead of waiting for Firebase to rotate it.
    reply.header(PUSH_TOKEN_HEADER, device?.pushToken ? PUSH_TOKEN_ON_FILE : PUSH_TOKEN_NONE);
    if (device?.updateChannel === "test" && stagingUpdateChannelEnabled() &&
        await hasUpdateChannelProof(id, req.headers).catch(() => false)) {
      reply.header(UPDATE_CHANNEL_HEADER, "test");
    }
    if (device) await touchLastSeen(device);
    if (wait && commands.length === 0) {
      const since = performance.now();
      leaveInFlight(req);
      reply.header(COMMAND_WAIT_HEADER, await wait.over);
      noteWaited(req, performance.now() - since);
    } else if (asksToWait) {
      reply.header(COMMAND_WAIT_HEADER, wait?.answerNow() ?? "off");
    }
    return commands;
  });

  /** Agent claims a single pending command before acking it (Phase 2b, #760 device row). */
  app.post("/:id/commands/:commandId/claim", { preHandler: requireFamily({ model: "device" }) }, async (req, reply) => {
    const { id, commandId } = req.params as { id: string; commandId: string };
    const user = req.user as { role?: string; deviceId?: string; sub?: string };
    if (user.role !== "device" || (user.deviceId ?? user.sub) !== id) return reply.code(403).send({ error: "forbidden" });
    const device = (req as unknown as { device: PolledDevice & { childId: string } }).device;
    if (device?.childId && !(await isReleaseCommand(id, commandId)) && !(await assertProcessingAllowed(device.childId, reply))) return;
    if (device?.childId) await settle(id, device.childId);
    const command = await claimDeviceCommand(id, commandId);
    if (!command) return reply.code(404).send({ error: "no_pending_command" });
    return { command };
  });

  /** Agent reports the outcome of a delivered command (Phase 2b). */
  app.post("/:id/commands/:commandId/ack", { preHandler: requireFamily({ model: "device" }) }, async (req, reply) => {
    const { id, commandId } = req.params as { id: string; commandId: string };
    const user = req.user as { role?: string; deviceId?: string; sub?: string };
    if (user.role !== "device" || (user.deviceId ?? user.sub) !== id) return reply.code(403).send({ error: "forbidden" });
    const parsed = AckSchema.safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const row = parsed.data.status === "lost"
      ? await takeBackConfirmation(id, commandId)
      : await ackDeviceCommand(id, commandId, parsed.data.status, parsed.data.detail);
    if (!row) {
      console.info(`[commands] ack device=${id} commandId=${commandId} outcome=not_delivered status=${parsed.data.status}`);
      return reply.code(404).send({ error: "no_delivered_command" });
    }
    console.info(`[commands] ack device=${id} commandId=${row.id} type=${row.type} status=${row.status}`);
    // #935: push `command_acked` on the family channel so the parent app refreshes command delivery
    // within seconds instead of staying on "pending". Never carry `row.payload` (may hold a witness
    // code before clearing) or free-text `detail`.
    const device = (req as unknown as {
      device?: PolledDevice & { childId?: string; child?: { familyId?: string } };
    }).device;
    // #1454 item 1: a phone confirming a command (e.g. Locate) is alive — refresh lastSeen/status.
    if (device) await touchLastSeen(device);
    const familyId = device?.child?.familyId ?? (user as { familyId?: string }).familyId;
    if (familyId) {
      // Best-effort after the durable DB write (#968 review): the shared Redis client has no command
      // timeout, so awaiting publish could stall the device's HTTP 200 ack even though the ack is saved.
      void publishFamilyEvent(familyId, {
        type: "command_acked",
        payload: {
          deviceId: id,
          commandId: row.id,
          type: row.type,
          status: row.status,
          ...(device?.childId ? { childId: device.childId } : {}),
        },
      }).catch((err) => {
        const errorKind = err instanceof Error && err.name ? err.name : "Error";
        req.log.warn({ familyId, deviceId: id, commandId: row.id, errorKind }, "command_acked publish failed");
      });
    }
    return { command: row };
  });

  /**
   * Parent view of a device's own request rate (roadmap 5.8): the counting half of the idle-request budget.
   * Counts only — per minute, per coarsened route, no bodies and no addresses — so this answers "how often does
   * this phone wake?" without becoming a record of what it did. Parent-only and family-scoped: the agent has no
   * reason to read its own accounting, and a sibling device must not be able to.
   *
   * Available with counting off (the production default), but it says so: `counting: false` and a `null`
   * `withinBudget`. An empty reading reported as "within budget" would turn "nobody was counting" into
   * "the phone is idle", which is the one answer this instrument exists to be unable to give.
   */
  app.get("/:id/requests", { preHandler: [requireParent, requireFamily({ model: "device", hidePending: true })] }, async (req) => {
    const { id } = req.params as { id: string };
    const windowParam = Number((req.query as { window?: string })?.window ?? BUDGET_WINDOW_MINUTES);
    const windowMinutes = Number.isFinite(windowParam) && windowParam > 0 && windowParam <= RETENTION_MINUTES ? Math.floor(windowParam) : BUDGET_WINDOW_MINUTES;
    const counting = countingEnabled();
    const counts = await readDeviceCounts(id);
    const result = summarise(counts, { windowMinutes });
    const threshold = idleBudgetThreshold();
    // `null` with counting off: no verdict from a number nobody recorded this hour.
    const within = counting ? withinBudget(result, threshold) : null;
    return {
      deviceId: id,
      counting,
      windowMinutes: result.windowMinutes,
      total: result.total,
      byRoute: result.byRoute,
      busiestWindow: result.busiest,
      // `null` means "no threshold measured yet" — a gate that reports rather than fails, by design.
      threshold,
      withinBudget: within,
    };
  });

  /** Parent view of recent commands and their delivery state (Phase 2b). Never consumes anything. */
  // #790: `hidePending` — the history read is a parent surface, so a pending row answers 404 there too.
  app.get("/:id/commands/history", { preHandler: [requireParent, requireFamily({ model: "device", hidePending: true })] }, async (req) => {
    const { id } = req.params as { id: string };
    const limit = Number((req.query as { limit?: string })?.limit ?? 20);
    const items = await listDeviceCommands(id, Number.isFinite(limit) ? limit : 20);
    return { items };
  });

  /**
   * #1108: one command's receipt by id, for a parent waiting on it. The history above stops at 100 rows, so a
   * command that fell out of it would otherwise look lost. Never the payload; an id of another device is 404.
   */
  app.get("/:id/commands/:commandId", { preHandler: [requireParent, requireFamily({ model: "device", hidePending: true })] }, async (req, reply) => {
    const { id, commandId } = req.params as { id: string; commandId: string };
    const command = await commandReceipt(id, commandId);
    if (!command) return reply.code(404).send({ error: "command_not_found" });
    return { command };
  });

  /**
   * The device's own push-token registration (FCM/APNs) — roadmap 1.5, #319. Device JWT only.
   *
   * The parent capability this path used to carry (`requireParent` + `requirePermission("devices")`,
   * audit finding 6 / #124) was **removed on purpose** — Claude, 2026-10-23, issue #319: a parent
   * writing a child's notification token has no legitimate caller, and leaving it there would keep a
   * capability nobody can use while the Android client points at the path it is refused. Do not
   * "restore" the parent shape, and do not drop the role gate as redundant: `requireOwnDevice()`
   * lets every parent token through, because for a parent token the family scope is the whole rule.
   * The role gate is `requireDeviceRole`, the same `403 device_role_required` refusal
   * `GET /:id/commands` sends inline.
   *
   * **One token, one device.** Push delivery addresses a registration token, not a row, so the token
   * is first cleared from any other device in the same transaction that this row adopts it. A phone
   * that is unpaired and paired again — possibly into another family — otherwise leaves its old row
   * waking a phone that now belongs to someone else.
   *
   * No consent gate: stop-ring stays allowed after consent is withdrawn (an earlier decision), and a
   * registration token is not the child's data. The response is `204` with no device object and no
   * token — nothing here is safe to echo, and a parent route no longer exists to shape it for.
   */
  app.post(
    "/:id/push-token",
    { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] },
    async (req, reply) => {
      const parsed = PushTokenSchema.safeParse(req.body);
      if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
      const { id } = req.params as { id: string };
      const { token } = parsed.data;
      await prisma.$transaction([
        prisma.device.updateMany({ where: { pushToken: token, id: { not: id } }, data: { pushToken: null } }),
        prisma.device.update({ where: { id }, data: { pushToken: token } }),
      ]);
      return reply.code(204).send();
    },
  );

  /** Store the latest device telemetry payload in Redis (UsageReporter / TelemetryUploader). */
  // Audit finding 5: `requireOwnDevice` closes the family-scoping gap — device A used to be able to
  // post telemetry for sibling B (refreshing B's lastSeen, battery and day totals). Plan 2.7 F2: a
  // parent token is refused too (`requireDeviceRole`); a future agent-write route composes both.
  app.post("/:id/telemetry", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const { id } = req.params as { id: string };
    const parsed = TelemetrySchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as {
      device: {
        id: string;
        childId: string;
        platform?: string;
        model?: string;
        lastSeen?: Date | null;
        lastBootAt?: Date | null;
        lastBootCount?: number | null;
        protectionRemovedAt?: Date | null;
        protectionRemovedReason?: string | null;
        child?: { familyId?: string; displayName?: string };
      };
    }).device;
    // ADR-0008 §2b: withdrawal of consent stops collection.
    if (device?.childId && !(await assertProcessingAllowed(device.childId, reply))) return;

    if (device?.childId && (await isPaused({ childId: device.childId }))) for (const field of USAGE_FIELDS) delete parsed.data[field];

    // Issue #867: one comparison decides whether this tick is a restart, and `now` is shared with the
    // lastSeen write below so the stored instant and the "as it was before this upload" row it was
    // compared against cannot disagree about when the tick happened.
    const now = new Date();
    const bootFamilyId = device?.child?.familyId;
    const boot = decideBootReport({
      bootedAt: parsed.data.bootedAt === undefined ? null : new Date(parsed.data.bootedAt),
      bootCount: parsed.data.bootCount ?? null,
      storedBootAt: device?.lastBootAt ?? null,
      storedBootCount: device?.lastBootCount ?? null,
      lastSeen: device?.lastSeen ?? null,
      now,
      maxAheadMs: ACTIVITY_CLOCK_SKEW_MS,
    });
    if (boot.kind === "clock_ahead") {
      // Same rule as an activity event from the future: a broken device clock is not a report. Dropping it
      // excludes both fields, and nothing is stored — so the next tick with a sane clock still sees the
      // count difference and reports the restart then.
      req.log.warn({ deviceId: id, bootedAt: boot.bootedAt.toISOString() }, "bootedAt ahead of the server clock; ignored");
    }
    // A first report and a counter that went backwards both name a new baseline rather than a restart: the
    // instant (and count) are recorded so the next tick can compare, and no parent is told a phone restarted
    // when the server has nothing to have seen it restart from (#884 review, blocker 1).
    const bootBaseline = boot.kind === "first_report" || boot.kind === "new_boot" ? boot : null;

    // ADR-0034 A2: a strict, enum-keyed, 4 KB-capped report. Parsed here rather than inside
    // `TelemetrySchema` so a bad one costs this field only — the rest of the upload is stored.
    const capabilityParse = parsed.data.capabilities === undefined ? null : parseCapabilities(parsed.data.capabilities, device?.platform);
    const capabilitiesOk = capabilityParse?.ok ?? false;
    let capabilitiesParsed = capabilityParse?.ok ? capabilityParse.value : undefined;
    let childAccountSince: ReturnType<typeof childAccountSinceUpdate> = {};
    // osra-security#6 item 2: a report without `profiles` keeps the stored value (decision 2, one level down).
    // ADR-0037: and a report without `groups` keeps the stored groups; #1627: the same for the always-open apps, whose
    // time of change also comes from the stored value. One read serves all, and the child-account time: no app sends both
    // `profiles` and `groups`, so a computer's report always comes through here.
    if (
      capabilitiesParsed &&
      (capabilitiesParsed.profiles === undefined ||
        capabilitiesParsed.groups === undefined ||
        capabilitiesParsed.client.app === "child-ios")
    ) {
      const stored = await prisma.device.findUnique({ where: { id }, select: { capabilities: true, childAccountSince: true } });
      childAccountSince = childAccountSinceUpdate(capabilitiesParsed, stored, now);
      const before = stored?.capabilities ?? null;
      capabilitiesParsed = withStoredAlwaysOpen(withStoredGroups(withStoredProfiles(capabilitiesParsed, before), before), before, now);
    }
    const capabilitiesIssue = capabilityParse && !capabilityParse.ok ? capabilityParse.issue : undefined;

    // Issue #475: store the applied rules version only if the server has actually issued it for this
    // child. A version from the future is a caller bug, not a report — logging it and dropping it keeps
    // the parent's "not picked up yet" line honest instead of clearing it on a bad number.
    const reportedVersion = parsed.data.appliedRulesVersion;
    if (reportedVersion !== undefined && device?.childId) {
      const issued = await prisma.ruleSet.findUnique({
        where: { childId: device.childId },
        select: { rulesVersion: true },
      });
      const current = issued?.rulesVersion ?? 0;
      if (reportedVersion <= current) {
        // Codex #1002 review (23 Nov): the phone now reports its applied version at once *and* on the periodic
        // upload, so two uploads can arrive out of order. The write only ever moves the stored version up, in
        // one statement, so a delayed report of 3 cannot overwrite a 4 that landed first (and two concurrent
        // reports cannot both claim the transition). A new pairing is a new device row (null), so its first
        // report is always taken.
        const written = await prisma.device.updateMany({
          where: { id, OR: [{ appliedRulesVersion: null }, { appliedRulesVersion: { lt: reportedVersion } }] },
          data: { appliedRulesVersion: reportedVersion },
        });
        // #865: tell the family's parents the moment its last reporting device catches up. Without this
        // the "hasn't picked this change up yet" line is refreshed only by an unrelated socket frame, so
        // a parent reads "not picked up" while the phone is already enforcing. The frame carries the
        // same reduced number the banner reads and nothing else: no rule content, no device detail.
        //
        // Only on the transition: the guarded write above changed the row only if this report moved the version
        // up, so an upload that repeats (or trails) a version the phone already reported does not publish —
        // otherwise every telemetry tick makes every open parent app refetch the family snapshot, changed or not.
        const advanced = (written?.count ?? 0) > 0;
        const familyId = (device as { child?: { familyId?: string } }).child?.familyId;
        if (familyId && advanced) {
          const siblings = await prisma.device.findMany({
            where: { childId: device.childId },
            select: { appliedRulesVersion: true },
          });
          const applied = familyAppliedVersion(siblings.map((sibling) => sibling.appliedRulesVersion));
          if (rulesAppliedReached(applied, current)) {
            await publishFamilyEvent(familyId, {
              type: "rules_applied",
              payload: { childId: device.childId, appliedRulesVersion: applied },
            }).catch((err) => {
              // The report is stored and the upload succeeded; a push that cannot be delivered is a
              // cache refresh the parent misses until the next frame, not a reason to fail the upload.
              req.log.warn({ err, familyId }, "rules_applied publish failed (telemetry)");
            });
          }
        }
      } else {
        req.log.warn({ deviceId: id, reportedVersion, issued: current }, "appliedRulesVersion above the issued version; ignored");
      }
    }

    // #1729: validate dated usage windows before caching or mutating rollups.
    let validatedUsageWindows = null;
    let endedWindows = 0;
    if (parsed.data.usageWindows && parsed.data.usageWindows.length > 0) {
      // A window that began in an earlier settings period holds minutes from it, so it is left out whole. The list
      // stays a list, also when it is empty, so the top-level minutes are not counted instead.
      const period = await loadConsentPeriod(device.childId);
      const current = parsed.data.usageWindows.filter(
        (w) => !fromEndedPeriod(period, { reference: w.consentPeriod, capturedAt: w.startedAt }),
      );
      endedWindows = parsed.data.usageWindows.length - current.length;
      const checked = validateUsageWindows(current, now);
      if (!checked.ok) {
        return reply.status(400).send({ error: "invalid_usage_window", reason: checked.reason });
      }
      validatedUsageWindows = checked.windows;
    }

    // `bootedAt`/`bootCount` are device state, not the latest payload: they live on `Device.lastBootAt` /
    // `Device.lastBootCount` (written below) and are read back there, so copying them into the cached blob
    // would be a second source of truth — and a clock-ahead report that was dropped would keep reappearing.
    // `usageWindows` is stripped from the Redis snapshot so multi-day offline batches never bloat the cache.
    const {
      capabilities: rawCapabilities,
      bootedAt: _bootedAt,
      bootCount: _bootCount,
      osVersion: rawOsVersion,
      usageWindows: _usageWindows,
      ...telemetryFields
    } = parsed.data;
    const osVersion = reportedOsVersion(rawOsVersion);
    await setJson(`device:${id}:telemetry`, { ...telemetryFields, receivedAt: new Date().toISOString() }, 86400);

    // Issue #830/S1 & #1729: when `usageWindows` is present and non-empty, ingest usage exclusively from
    // `usageWindows` (ignoring top-level `totalMinutes`/`appUsage`/`perAppMinutes` so dual-sending clients
    // never double-count). If persistence fails before commit, return retryable 503 so the child device
    // retains its sealed pending batch instead of advancing its watermark on a false 2xx (Codex #1837).
    // Legacy clients omitting `usageWindows` keep the existing best-effort receipt-date path unchanged.
    if (device?.childId && validatedUsageWindows) {
      let calendar;
      let result;
      try {
        calendar = await readFamilyUsageCalendar(device.childId);
        result = await recordUsageTelemetryWindows(device.childId, id, validatedUsageWindows, now, calendar);
      } catch (err) {
        req.log.warn({ err }, "usage window rollup write failed (telemetry)");
        return reply.code(503).send({ error: "usage_window_persistence_failed" });
      }
      if (result.overlapRejected > 0) {
        // Claude #1729 ruling: counter-only observability (zero content).
        req.log.warn(
          { metric: "telemetry_usage_window_overlap_rejected", count: result.overlapRejected },
          "telemetry usage window overlap rejected",
        );
      }
      if (!calendar && result.acceptedTodayUtcMinutes > 0) {
        try {
          const childUsageKey = `usage:child:${device.childId}:${now.toISOString().slice(0, 10)}`;
          const redis = getRedis();
          await redis.incrby(childUsageKey, result.acceptedTodayUtcMinutes);
          await redis.expire(childUsageKey, 86400 * 2);
        } catch (err) {
          req.log.warn({ err }, "usage redis cache increment failed after durable window commit");
        }
      }
    } else {
      const appUsageEntries =
        parsed.data.appUsage && parsed.data.appUsage.length > 0
          ? parsed.data.appUsage
          : Object.entries(parsed.data.perAppMinutes ?? {}).map(([packageId, minutes]) => ({ packageId, minutes }));
      const totalMinutes = parsed.data.totalMinutes ?? 0;
      if (device?.childId && (totalMinutes > 0 || appUsageEntries.length > 0)) {
        try {
          const calendar = await readFamilyUsageCalendar(device.childId);
          if (!calendar && totalMinutes > 0) {
            const childUsageKey = `usage:child:${device.childId}:${now.toISOString().slice(0, 10)}`;
            const redis = getRedis();
            await redis.incrby(childUsageKey, totalMinutes);
            await redis.expire(childUsageKey, 86400 * 2);
          }
          await recordUsageTelemetry(device.childId, id, totalMinutes, appUsageEntries, now, calendar);
        } catch (err) {
          req.log.warn({ err }, "usage rollup write failed (telemetry)");
        }
      }
    }

    // A device that reports telemetry is alive: refresh lastSeen/battery so the
    // parent app shows a meaningful "online" state. `now` is the instant the boot comparison above used.
    // #1419: unless its protection was removed with the PIN and Device Admin is still gone — that phone is
    // deliberately unprotected, so it leaves the online list at the removal and stays off it until it pairs
    // again or reports the admin granted again.
    const adminGranted = capabilitiesOk && capabilitiesParsed?.grants.device_admin === "granted";
    const priorRemovedAt = (device as unknown as { protectionRemovedAt?: Date | null }).protectionRemovedAt ?? null;
    const priorRemovedReason =
      (device as unknown as { protectionRemovedReason?: string | null }).protectionRemovedReason ?? null;
    const protectionOff = protectionOffAt(priorRemovedAt, adminGranted, priorRemovedReason, now);
    // osra-security#115: never write `status` or clear `protectionRemovedAt` from an earlier request
    // snapshot. First write updates metadata only (`lastSeen`, battery, grants, capabilities, boot);
    // second awaited write transitions `status` atomically via a conditional `updateMany` guarded on
    // `protectionRemovedAt` at write time in BOTH directions so neither a newer PIN removal nor a
    // newer Device Admin recovery is ever overwritten by a stale snapshot.
    await prisma.device.update({
      where: { id },
      data: {
        lastSeen: now,
        ...(parsed.data.batteryPct !== undefined ? { batteryPct: parsed.data.batteryPct } : {}),
        // ADR-0060 decision 7: in the write this upload already makes, so it costs no extra statement.
        ...(osVersion !== null ? { osVersion } : {}),
        // #442: an upload without the field (older app, iPhone) leaves the stored answer alone.
        ...(typeof parsed.data.appInfoShared === "boolean" ? { appInfoShared: parsed.data.appInfoShared } : {}),
        // Issue #221 (D1): the latest grant report wins; omitting the field leaves the stored value
        // untouched (an old agent does not erase what a newer one reported). The report is timestamped
        // so the command route can tell a fresh grant from a stale one (a refusal on a stale report
        // tells the parent to fix something the child already fixed).
        ...(parsed.data.locationGrant !== undefined
          ? { locationGrant: parsed.data.locationGrant, locationGrantReportedAt: new Date() }
          : {}),
        // ADR-0034 A2/A4: the latest report wins, the SERVER's receipt time is the only clock, and an
        // upload without the field leaves the stored report alone (an old agent cannot erase a newer one).
        ...(capabilitiesOk
          ? { capabilities: capabilitiesParsed as Prisma.InputJsonValue, capabilitiesReportedAt: new Date() }
          : {}),
        ...childAccountSince,
        // Issue #867: a new boot and a first report both write the baseline that the next tick compares
        // against, in the same update that refreshes `lastSeen`. A tick that repeats the same boot writes
        // nothing — not even a moved instant, which here means the clock moved rather than the phone.
        ...(bootBaseline ? { lastBootAt: bootBaseline.bootedAt } : {}),
        // Only a report that carried a count writes one: an older agent cannot erase a newer count, and a
        // report that omits it leaves the stored count alone — that report uses the instant fallback, and
        // the count decides again as soon as one arrives.
        ...(bootBaseline && bootBaseline.bootCount !== null ? { lastBootCount: bootBaseline.bootCount } : {}),
        // Reviewed on #884 (Fable): an in-place agent upgrade reaches a row that has an instant but no counter.
        // Recording the counter on that first count-bearing tick, without touching the instant and without an
        // alert, is what moves the restart decision off the wall clock for every existing device after one
        // tick instead of after the next reboot.
        ...(boot.kind === "same_boot_adopt_count" ? { lastBootCount: boot.bootCount } : {}),
      },
    });
    if (protectionOff) {
      // osra-security#115: write `status: "offline"` ONLY if `protectionRemovedAt` is still non-null
      // at write time — a stale telemetry request must never overwrite a newer Device Admin recovery.
      await prisma.device.updateMany({
        where: { id, protectionRemovedAt: { not: null } },
        data: { status: "offline" },
      });
    } else if (adminGranted && priorRemovedAt !== null) {
      // #1419 + #1647 + osra-security#115: Device Admin granted again ends a `parent_pin` suppression
      // ONLY when `protectionRemovedAt` still equals `priorRemovedAt` at write time AND either the
      // row is not `unpaired_by_parent_pin` OR the bounded 60 s handoff window has elapsed (proving
      // the phone kept its credentials because unpair did not finish).
      const stickyCutoff = new Date(now.getTime() - UNPAIRED_BY_PARENT_PIN_STICKY_MS);
      await prisma.device.updateMany({
        where: {
          id,
          protectionRemovedAt: priorRemovedAt,
          OR: [
            { protectionRemovedReason: null },
            { protectionRemovedReason: { not: PROTECTION_REMOVED_REASON_UNPAIRED_BY_PARENT_PIN } },
            { protectionRemovedAt: { lte: stickyCutoff } },
          ],
        },
        data: {
          status: "online",
          protectionRemovedAt: null,
          protectionRemovedReason: null,
        },
      });
    } else {
      // #1419 + osra-security#115: without adminGranted (or when no prior removal existed),
      // `status: "online"` requires `protectionRemovedAt: null` at write time.
      await prisma.device.updateMany({
        where: { id, protectionRemovedAt: null },
        data: { status: "online" },
      });
    }
    if (device?.childId && parsed.data.computerZone !== undefined) {
      await recordComputerZone({ id, childId: device.childId, platform: device.platform ?? "" }, parsed.data.computerZone, now)
        .catch((err) => req.log.warn({ err, deviceId: id }, "computer time zone report failed (telemetry)"));
    }
    // ADR-0047: only this authenticated telemetry report may complete setup. Pair-claim and stored
    // reports are deliberately excluded; a failed protected-alert write rolls back this attempt, and
    // a failed rollback is recovered by retrying the deduped alert on a later all-ready report.
    if (capabilitiesOk && capabilitiesParsed) {
      await completeDeviceSetupIfReady(device as unknown as SetupTransitionDevice, capabilitiesParsed, now)
        .catch((err) => req.log.warn({ err, deviceId: id }, "device setup completion failed (telemetry)"));
      await alertMissingPermissionsFromReport(device as unknown as SetupTransitionDevice, capabilitiesParsed, now)
        .catch((err) => req.log.warn({ err, deviceId: id }, "device permission notice failed (telemetry)"));
      if (
        capabilitiesParsed.client.app === "child-android" &&
        capabilitiesParsed.client.flavour === "full" &&
        capabilitiesParsed.client.build > 0
      ) {
        await clearOpenUpdateBlockedAlertsForBuild(id, capabilitiesParsed.client.build, now)
          .catch((err) => req.log.warn({ err, deviceId: id }, "clear open update_blocked alerts failed (telemetry)"));
      }
      const recoveryFamilyId = (device as unknown as SetupTransitionDevice).child?.familyId;
      const admin = capabilitiesParsed.grants.device_admin;
      if (recoveryFamilyId && (admin === "granted" || admin === "missing")) {
        await noteAdminAfterBatterySetting({ deviceId: id, familyId: recoveryFamilyId, admin, now })
          .catch((err) => req.log.warn({ err, deviceId: id }, "device admin after battery setting failed (telemetry)"));
      }
      if (
        recoveryFamilyId &&
        capabilitiesParsed.grants.accessibility === "granted" &&
        capabilitiesParsed.features.app_blocking === "ready"
      ) {
        await markOpenAccessibilityOffAlertsRestored({
          deviceId: id,
          familyId: recoveryFamilyId,
          restoredAt: now,
          source: "telemetry",
        }).catch((err) => req.log.warn({ err, deviceId: id }, "accessibility recovery metadata stamp failed (telemetry)"));
      }
    }
    if (boot.kind === "new_boot" && bootFamilyId) {
      // Issue #867 / #889: the restart itself, reported by the phone because the 30-minute silence window
      // can never see a 1–2 minute gap. Carries `bodyKey: "alertBodyDeviceRestarted"` so updated parent apps
      // localize in the parent's language while `body` stays the English compatibility floor.
      try {
        // The fallback body is stored in English using the family's zone (ADR-0017/ADR-0020).
        const family = await prisma.family.findUnique({ where: { id: bootFamilyId }, select: { timezone: true } });
        const familyTimeZone = family?.timezone?.trim() || "UTC";
        const utcOffsetMinutes = zonedUtcOffsetMinutes(boot.bootedAt, familyTimeZone);
        const rawModel = deviceDisplayName(device);
        await raiseAlertOnce({
          childId: device.childId,
          familyId: bootFamilyId,
          deviceId: id,
          severity: boot.severity,
          category: "device_restarted",
          title: "Device restarted",
          body: bootReportBody(boot, rawModel || "A phone", familyTimeZone, now),
          bodyKey: "alertBodyDeviceRestarted",
          params: {
            model: rawModel,
            bootedAt: boot.bootedAt.toISOString(),
            gapMinutes: boot.gapMinutes,
            timeZone: familyTimeZone,
            utcOffsetMinutes,
          },
          metadata: {
            type: "device_restarted",
            bootedAt: boot.bootedAt.toISOString(),
            gapMinutes: boot.gapMinutes,
            timeZone: familyTimeZone,
            utcOffsetMinutes,
            lastSeen: boot.previousLastSeen?.toISOString() ?? null,
          },
          // #225: two API instances can both read the pre-upload row and both decide "new boot"; keying on
          // the boot (its counter too, since that is what decided it, and an instant can repeat when the
          // clock was moved) makes the loser a no-op instead of a second push for one restart.
          dedupeKey: `boot|${boot.bootedAt.toISOString()}|${boot.bootCount ?? "instant"}`,
          childName: device.child?.displayName,
        });
      } catch (err) {
        // The instant is stored and the upload succeeded. A restart the parent does not hear about is a
        // missed notification, not a reason to fail the tick that carried it.
        req.log.warn({ err, deviceId: id }, "device_restarted alert failed (telemetry)");
      }
    }
    if (rawCapabilities !== undefined && !capabilitiesOk) {
      // A2: refused with 400 **for the capabilities field**, and the rest of the upload is stored above.
      req.log.warn({ deviceId: id }, "capabilities report refused; the rest of the telemetry was stored");
      return reply.code(400).send({
        error: "invalid_capabilities",
        fieldErrors: { capabilities: capabilitiesIssue ?? "invalid" },
        accepted: true,
      });
    }
    return reply.code(202).send({
      accepted: true,
      ...(endedWindows > 0 ? { refused: endedWindows, refusedReasons: { [CONSENT_PERIOD_ENDED]: endedWindows } } : {}),
    });
  });

  // Keep the raw-body parser local. The site report is a device request that can page the
  // parent, so it requires both the own-device JWT and the same device's v2 HMAC signer.
  app.register(async (siteReports) => {
    registerRawBodyParser(siteReports);
    siteReports.post("/:id/suggestive-site-visit", {
      bodyLimit: 1024,
      preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()],
    }, async (req, reply) => {
      const device = (req as unknown as {
        device?: { id: string; childId: string; platform: string; pairedAt: Date | null; protectionRemovedAt: Date | null };
      }).device;
      if (!suggestiveSiteAlertsEnabled() || !device || device.platform !== "android" || !device.pairedAt || device.protectionRemovedAt) {
        return reply.code(404).send({ error: "not_found" });
      }
      const parsed = suggestiveSiteVisitSchema.safeParse(req.body);
      if (!parsed.success) return reply.code(400).send({ error: "invalid_site_domain" });
      const signature = await authenticateInternalRequest(
        (req as { rawBody?: string }).rawBody, req.headers[HEADER_SIGNATURE], req.headers,
      );
      if (!signature.valid || signature.version !== 2 ||
          signature.device?.id !== device.id || signature.device.childId !== device.childId) {
        return reply.code(401).send({ error: "invalid_signature" });
      }
      if (await isPaused({ childId: device.childId })) return reply.code(202).send({ accepted: true });
      const outcome = await recordSuggestiveSiteVisit(device, parsed.data.domain, req.log, parsed.data.consentPeriod);
      if (outcome === CONSENT_PERIOD_ENDED) return reply.code(403).send({ error: CONSENT_PERIOD_ENDED });
      if (outcome === "missing") return reply.code(404).send({ error: "not_found" });
      if (outcome === "consent_required") return reply.code(428).send({ error: "parental_consent_required" });
      return reply.code(202).send({ accepted: true });
    });
  });

  /** Ingest a batch of activity events (urls, app usage, calls, SMS) from a device agent (#4). */
  // Same rule as /telemetry: device tokens only (plan 2.7 F2), and only their own row.
  app.post("/:id/activity", { preHandler: [requireFamily({ model: "device" }), requireDeviceRole, requireOwnDevice()] }, async (req, reply) => {
    const { id } = req.params as { id: string };
    const parsed = ActivityBatchSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const device = (req as unknown as { device: PolledDevice & { id: string; childId: string } }).device;
    // ADR-0008 §2b: withdrawal of consent stops collection.
    if (device?.childId && !(await assertProcessingAllowed(device.childId, reply))) return;
    if (device?.childId && (await isPaused({ childId: device.childId }))) {
      await touchLastSeen(device);
      return reply.code(202).send({ accepted: parsed.data.events.length });
    }
    const at = new Date();
    // #1853: refuse (never clamp) `app_usage` rows older than ACTIVITY_MAX_AGE_MS (7 days) so no
    // client can shift backlog minutes onto the bound's calendar day. URL/call/SMS keep #260 clamping.
    const acceptedInputEvents: typeof parsed.data.events = [];
    let refusedStaleAppUsage = 0;
    let refusedEnded = 0;
    let refusedCallsAndTexts = 0;
    const period = await loadConsentPeriod(device.childId);
    const callsAndTextsRefusal = parsed.data.events.some((event) => CALL_AND_TEXT_TYPES.includes(event.type))
      ? await callTextListRefusalFor(device.childId)
      : null;
    for (const event of parsed.data.events) {
      // An event from an earlier settings period is never stored or counted.
      if (fromEndedPeriod(period, { reference: event.consentPeriod, capturedAt: event.ts })) {
        refusedEnded++;
        continue;
      }
      // No calls and no text messages for a family in the United States, or without the parent's yes to the list.
      // Counted, never logged with content.
      if (callsAndTextsRefusal && CALL_AND_TEXT_TYPES.includes(event.type)) {
        refusedCallsAndTexts++;
        continue;
      }
      if (isStaleAppUsageEvent(event, at)) {
        refusedStaleAppUsage++;
        continue;
      }
      acceptedInputEvents.push(event);
    }
    if (refusedStaleAppUsage > 0) {
      req.log.warn(
        { metric: "activity_stale_app_usage_refused", count: refusedStaleAppUsage },
        "refused app_usage activity events older than bound",
      );
    }
    // Filter out live-activity heartbeat snapshots from persistent historical log (BUG-002), then apply
    // the site-name gate before anything is stored: a `url` event that may not be kept is dropped here,
    // and a kept one carries only its host, so the raw log never holds a path or query (#841 Fable B1).
    const siteNames = siteNamesEnabled();
    const persistentEvents = gateActivityEvents(
      acceptedInputEvents.filter(
        (e) => !(e.type === "app_usage" && (e.payload as Record<string, unknown>)?.live === true),
      ) as Array<{ ts?: string; type: string; payload: Record<string, unknown> }>,
      siteNames,
    );
    if (persistentEvents.length > 0) {
      const calendar = await readFamilyUsageCalendar(device.childId);
      const dated = (events: typeof persistentEvents) => events.map((event) => ({
        ...event, ts: activityEventTs(event.ts, at).toISOString(),
      }));
      if (calendar) {
        // Retain the assigned calendar date alongside each raw event and commit both writes together.
        // Resolve the child's cutover inside the transaction under `usage-cutover:${childId}` so
        // `rawRows[i].usageLocalDay` and `recordActivityUsage` agree with any concurrent writer.
        await storeOneUploadAtATime(id, async (tx) => {
          const datedEvents = dated(await withoutStoredEvents(tx, device.childId, id, persistentEvents));
          if (datedEvents.length === 0) return;
          const resolvedCutover = await resolveUsageCutoverInTx(tx, device.childId, calendar);
          const resolvedCalendar = resolvedCutover.startDay
            ? { ...calendar, startDay: resolvedCutover.startDay, cutoverAt: resolvedCutover.cutoverAt }
            : calendar;
          const rawRows = datedEvents.map((e) => {
            const ts = new Date(e.ts);
            const usageLocalDay = e.type === "app_usage" ? activityUsageDay(ts, resolvedCalendar, at) : null;
            return {
              childId: device.childId,
              deviceId: id,
              ts,
              type: e.type,
              payload: e.payload as Prisma.InputJsonValue,
              ...(usageLocalDay ? { usageLocalDay } : {}),
            };
          });
          await tx.activityEvent.createMany({ data: rawRows });
          await recordActivityUsage(device.childId, id, datedEvents, {
            siteNames,
            calendar: resolvedCalendar,
            at,
            tx,
            cutoverResolved: true,
          });
        });
      } else {
        const freshEvents = await storeOneUploadAtATime(id, async (tx) => {
          const fresh = await withoutStoredEvents(tx, device.childId, id, persistentEvents);
          if (fresh.length > 0) {
            await tx.activityEvent.createMany({
              data: dated(fresh).map((e) => ({
                childId: device.childId,
                deviceId: id,
                ts: new Date(e.ts),
                type: e.type,
                payload: e.payload as Prisma.InputJsonValue,
              })),
            });
          }
          return fresh;
        });
        try {
          await recordActivityUsage(device.childId, id, freshEvents, { siteNames, at });
        } catch (err) {
          req.log.warn({ err }, "usage rollup write failed (activity)");
        }
      }
    }
    // Live activity (#29): broadcast the latest accepted app_usage event of the batch so the
    // parent dashboard's live chip updates without polling (never broadcast a refused stale row).
    const latestAppUsage = [...acceptedInputEvents].reverse().find((e) => e.type === "app_usage");
    const familyId = (device as { child?: { familyId?: string } }).child?.familyId;
    if (latestAppUsage && familyId) {
      const payload = latestAppUsage.payload as Record<string, unknown>;
      try {
        await publishFamilyEvent(familyId, {
          type: "live_activity",
          payload: {
            childId: device.childId,
            deviceId: id,
            app: payload.app,
            minutesToday: payload.minutes,
            ts: latestAppUsage.ts ?? new Date().toISOString(),
          },
          ts: new Date().toISOString(),
        });
      } catch {
        // Best-effort live update: ingestion must not fail when the realtime bus is down.
      }
    }
    // #1454 item 1: live-activity heartbeats and call/SMS batches prove the phone is alive.
    await touchLastSeen(device);
    return reply.code(202).send({
      accepted: acceptedInputEvents.length,
      ...(refusedStaleAppUsage + refusedEnded + refusedCallsAndTexts > 0
        ? {
            refused: refusedStaleAppUsage + refusedEnded + refusedCallsAndTexts,
            refusedReasons: {
              ...(refusedStaleAppUsage > 0 ? { stale_app_usage_timestamp: refusedStaleAppUsage } : {}),
              ...(refusedEnded > 0 ? { [CONSENT_PERIOD_ENDED]: refusedEnded } : {}),
              ...(callsAndTextsRefusal && refusedCallsAndTexts > 0 ? { [callsAndTextsRefusal]: refusedCallsAndTexts } : {}),
            },
          }
        : {}),
    });
  });

  /**
   * Unenroll a device from the family; revokes its long-lived JWT (handoff item 4).
   * #742: requires fresh parent re-authentication (`ReauthSchema`: password + TOTP when MFA is
   * enabled) behind `AUTH_RATE_LIMIT`, matching `DELETE /v1/family/children/:id` (#1385).
   */
  app.delete("/:id", {
    preHandler: [requireParent, requirePermission("devices"), requireFamily({ model: "device" })],
    config: { rateLimit: AUTH_RATE_LIMIT },
  }, async (req, reply) => {
    const parsed = ReauthSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    const refusal = await checkReauth(parent, parsed.data);
    if (refusal) return reply.code(401).send({ error: refusal });
    if (await refusedAfterReset(parent.id, reply)) return reply;

    const { id } = req.params as { id: string };
    const target = (
      req as unknown as { device?: { id?: string; childId?: string; pushToken?: string | null; platform?: string | null; pairedAt?: Date | null } }
    ).device;
    await prisma.$transaction(async (tx) => {
      if (target?.childId) {
        await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${target.childId} FOR UPDATE`;
      }
      await tx.device.delete({ where: { id } });
      if (target?.pairedAt) await tx.family.updateMany({ where: { id: parent.familyId }, data: { membersChangedAt: new Date() } });
    });
    // Security state, not residue (#56, ADR-0032): once the row is gone, the row's absence is what
    // makes the device's 10-year JWT answer 401 (server.ts preHandler, and the hook below). The keys
    // are the cache of that fact — `revoked:device:<id>` for the common answer and the removal of
    // `device:live:<id>` for the positive one — and the write fails closed: an unpair that could not
    // publish its revocation must not report success.
    await markDeviceRevoked(id);
    // #1129 / #539: wake the revoked phone after revocation is published so it hits `401 device_revoked`
    // and completes local unlink promptly instead of waiting for the next periodic poll tick.
    const nowIso = new Date().toISOString();
    await publishJson(`device:${id}:commands`, { type: "device_revoked", deviceId: id, ts: nowIso }).catch(() => undefined);
    wakeRevokedDeviceDetached({
      id,
      pushToken: target?.pushToken ?? null,
      platform: target?.platform ?? "android",
    });
    return { deleted: true, id };
  });

  // #351: the revoked-device refusal for a device JWT is the global sessionGuard hook's job
  // (server.ts, before every route). This router used to repeat it with a Redis GET per request.
}
