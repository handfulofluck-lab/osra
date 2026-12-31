import { Prisma } from "@prisma/client";
import { prisma } from "../../db.js";
import { FcmProvider, loadServiceAccountFromEnv } from "./fcm.js";
import { ApnsProvider, loadApnsConfigFromEnv } from "./apns.js";
import { buildDeviceRingMessage, buildDeviceWakeMessage, buildParentAlertMessage, knownMessage, sosDeliveryId } from "./messages.js";
import { remoteProviders } from "./remote.js";
import type { PushMessage, PushPlatform, PushProvider, PushResult } from "./types.js";
import { levelFor, type NotificationLevel } from "../notificationLevels.js";
import { deviceDisplayName } from "../deviceDisplayName.js";
import { lockDeviceWithOwner } from "../deviceOwnerLock.js";
import { rememberUnreadCritical } from "./unread-critical.js";
import { releaseRingDismissalPush, reserveRingDismissalPush, ringMetadataObject } from "./ring-dismissal.js";
import { planSecondRemovalWake } from "./second-removal-wake.js";
import { collectRuleWake } from "./rule-wake.js";

export * from "./messages.js";

/**
 * Parent notification policy (Phase 2a). Given an alert, decide which parents' devices receive a
 * push, build one message, fan it out through the configured providers, and prune dead tokens.
 *
 * Providers are resolved once from env. With none configured the registry is empty and
 * `notifyParentsOfAlert` is a no-op that logs once per process — the API never fails an alert
 * write because push is unavailable.
 */

export interface AlertLike {
  id: string;
  childId: string | null;
  severity: string;
  category: string;
  title: string;
  body: string;
  createdAt?: Date | string;
  metadata?: unknown;
}

type Severity = "info" | "warning" | "critical";
const SEVERITY_RANK: Record<Severity, number> = { info: 0, warning: 1, critical: 2 };

/** Alerts at or above this severity are pushed. Env `PUSH_MIN_SEVERITY`, default "info". */
export function minPushSeverity(env: NodeJS.ProcessEnv = process.env): Severity {
  const v = env.PUSH_MIN_SEVERITY as Severity | undefined;
  return v && v in SEVERITY_RANK ? v : "info";
}

export function shouldPush(alert: Pick<AlertLike, "severity" | "category" | "metadata"> | null | undefined, min: Severity): boolean {
  if (!alert) return false;
  if (alert.category === "ring" && ringMetadataObject(alert.metadata).state === "parent_stopped") return false;
  const sev = (alert.severity as Severity) in SEVERITY_RANK ? (alert.severity as Severity) : "info";
  // Issue #889 (UI/UX Bureau ruling): routine `info` restarts (< 30 min gap) stay in the Alerts list
  // and unread badge without waking the parent's phone; `warning` restarts (>= 30 min gap) still push.
  if (alert.category === "device_restarted" && sev === "info") return false;
  // #1010: the informational agent-update notice stays in Alerts without waking the phone.
  // Other informational tamper rows, such as setup completion, keep their established delivery policy.
  const tamperType = typeof alert.metadata === "object" && alert.metadata !== null && !Array.isArray(alert.metadata)
    ? (alert.metadata as Record<string, unknown>).type
    : undefined;
  if (alert.category === "tamper" && sev === "info" && tamperType === "replaced") return false;
  // #1108 (P7): a PIN reset always reaches every parent, whatever the severity floor.
  if (alert.category === "sos" || alert.category === "tamper" || alert.category === "device_pin_reset") return true;
  return SEVERITY_RANK[sev] >= SEVERITY_RANK[min];
}

/** Registry of providers keyed by platform. Built lazily from env; replaceable in tests. */
let registry: Map<PushPlatform, PushProvider> | null = null;
let warnedUnconfigured = false;

export function setPushProviders(providers: PushProvider[] | null): void {
  registry = providers ? new Map(providers.map((p) => [p.platform, p])) : null;
  warnedUnconfigured = false;
}

export function getPushProviders(): Map<PushPlatform, PushProvider> {
  if (registry) return registry;
  const providers: PushProvider[] = remoteProviders();
  if (providers.length > 0) return (registry = new Map(providers.map((p) => [p.platform, p])));
  const sa = loadServiceAccountFromEnv();
  if (sa) providers.push(new FcmProvider(sa));
  const apns = loadApnsConfigFromEnv();
  if (apns) providers.push(new ApnsProvider(apns));
  registry = new Map(providers.map((p) => [p.platform, p]));
  return registry;
}

/**
 * Every push leaves through here, in every environment. Production's push sender refuses a message that is not on its
 * list, so the same check runs in tests and on staging: a forgotten entry fails there first, not only in production.
 */
export async function sendPush(provider: PushProvider, token: string, message: PushMessage): Promise<PushResult> {
  if (knownMessage(provider.platform, message)) return provider.send(token, message);
  console.error("[push] not sent: this message has no entry in knownMessage (lib/push/messages.ts)");
  return { ok: false, invalidToken: false, reason: "message not on the push list" };
}

/**
 * A parent's token is always an FCM token: the parent app mints it with `firebase_messaging` on Android and
 * on iOS alike (#360), and the Firebase JS SDK mints web tokens too. So every parent platform rides the FCM
 * provider. APNs would answer BadDeviceToken for an FCM token, which reads as dead and would prune the row
 * on every alert (#391 review). Raw APNs tokens are the child iPhone's only ([deviceWakeProviderFor]).
 */
function providerFor(_platform: PushPlatform, providers: Map<PushPlatform, PushProvider>): PushProvider | undefined {
  return providers.get("android");
}

/**
 * The provider that can wake a child device. A child iPhone's token is a raw APNs token (5.5 PR D): only
 * APNs can deliver it, and only under the child agent's topic. FCM answers 400 INVALID_ARGUMENT for it,
 * which reads as a dead token and would clear it, so an iPhone never falls back to FCM here. Parents' tokens
 * are FCM tokens on every platform, so they go through [providerFor] instead.
 */
function deviceWakeProviderFor(platform: PushPlatform, providers: Map<PushPlatform, PushProvider>): PushProvider | undefined {
  if (platform === "ios") {
    const apns = providers.get("ios");
    return apns?.canWakeDevices ? apns : undefined;
  }
  return providerFor(platform, providers);
}

/**
 * Could [notifyDeviceWake] reach this device right now: a token on file and a provider for its
 * platform. It says nothing about delivery (#353 uses it to choose the poll cadence, and a token the
 * provider rejects is cleared on the first failed wake, which flips this to false for the next poll).
 */
export function canWakeDevice(device: { platform?: string | null; pushToken?: string | null } | null | undefined): boolean {
  if (!device?.pushToken) return false;
  return deviceWakeProviderFor((device.platform ?? "android") as PushPlatform, getPushProviders()) !== undefined;
}

export interface NotifyOutcome {
  recipients: number;
  delivered: number;
  pruned: number;
  skipped: "severity" | "no_providers" | "no_tokens" | "prefs" | "coalesced" | null;
}

export type PushErrorClass =
  | "unregistered"
  | "topic_mismatch"
  | "invalid_token"
  | "third_party_auth"
  | "auth_error"
  | "rate_limited"
  | "invalid_request"
  | "provider_unavailable"
  | "network_error"
  | "provider_error";

type CleanupStatus = "none" | "ok" | "failed";
type OutcomeSkipLabel = NonNullable<NotifyOutcome["skipped"]> | "error" | "none";

const KNOWN_PLATFORMS = new Set(["android", "ios", "web"]);
const KNOWN_SEVERITIES = new Set(["info", "warning", "critical"]);

function safePlatform(value: unknown): string {
  return typeof value === "string" && KNOWN_PLATFORMS.has(value) ? value : "unknown";
}

function safeSeverity(value: unknown): string {
  return typeof value === "string" && KNOWN_SEVERITIES.has(value) ? value : "none";
}

function safeCategory(value: unknown): string {
  return typeof value === "string" && /^[a-z0-9_]{1,40}$/.test(value) ? value : "none";
}

/**
 * Bucket a failed provider response into a closed operator-scannable error class (#1028).
 * Distinguishes APNs/Firebase third-party auth mismatches (`THIRD_PARTY_AUTH_ERROR`) from
 * dead tokens, OAuth failures, rate limits, malformed payloads, and transient provider outages.
 */
export function classifyPushError(result: { invalidToken?: boolean; reason?: string }): PushErrorClass {
  const reason = (result.reason ?? "").trim();
  if (/\b(UNREGISTERED|Unregistered|NOT_FOUND)\b/.test(reason) || /\bHTTP (404|410)\b/.test(reason)) {
    return "unregistered";
  }
  if (/\bDeviceTokenNotForTopic\b/.test(reason)) {
    return "topic_mismatch";
  }
  if (result.invalidToken || /\bBadDeviceToken\b/.test(reason)) {
    return "invalid_token";
  }
  if (/\bTHIRD_PARTY_AUTH_ERROR\b/.test(reason)) {
    return "third_party_auth";
  }
  if (
    /\b(SENDER_ID_MISMATCH|UNAUTHENTICATED|PERMISSION_DENIED|InvalidProviderToken|ExpiredProviderToken|BadCertificate|BadCertificateEnvironment)\b/.test(
      reason,
    ) ||
    /\bHTTP (401|403)\b/.test(reason) ||
    /oauth/i.test(reason)
  ) {
    return "auth_error";
  }
  if (/\b(QUOTA_EXCEEDED|TooManyRequests)\b/.test(reason) || /\bHTTP 429\b/.test(reason)) {
    return "rate_limited";
  }
  if (/\b(INVALID_ARGUMENT|BadMessageId|PayloadTooLarge)\b/.test(reason) || /\bHTTP 400\b/.test(reason)) {
    return "invalid_request";
  }
  if (/\b(UNAVAILABLE|INTERNAL|ServiceUnavailable|InternalServerError)\b/.test(reason) || /\bHTTP 5\d\d\b/.test(reason)) {
    return "provider_unavailable";
  }
  if (/\b(ECONNRESET|ECONNREFUSED|ETIMEDOUT|EPIPE|EAI_AGAIN|ENOTFOUND|socket|fetch failed|network|timeout)\b/i.test(reason)) {
    return "network_error";
  }
  return "provider_error";
}

function logParentAlertOutcome(summary: {
  recipients: number;
  delivered: number;
  stale: number;
  pruned: number;
  failed: number;
  cleanup: CleanupStatus;
  skipped: OutcomeSkipLabel;
  category?: unknown;
  severity?: unknown;
  platforms?: string;
}): void {
  const platformPart = summary.platforms ? ` platforms=${summary.platforms}` : "";
  console.info(
    `[push] parent alert outcome recipients=${summary.recipients} delivered=${summary.delivered} stale=${summary.stale} pruned=${summary.pruned} failed=${summary.failed} cleanup=${summary.cleanup} skipped=${summary.skipped} category=${safeCategory(summary.category)} severity=${safeSeverity(summary.severity)}${platformPart}`,
  );
}

/**
 * Fan an alert out to every push token of every parent in the family. Never throws: push is
 * best-effort and the alert row is already committed when this runs.
 *
 * [#1028] Every call writes exactly one aggregate outcome line (counts, stale vs pruned cleanup
 * status, skip reason, platform histogram, closed category/severity — never tokens, raw provider
 * strings, message ids, database ids, or exception objects) and every per-recipient send writes
 * one closed-classification line (platform, provider, status, errorClass).
 */
/** The parents an alert may reach: a guardian needs the `alerts` permission (ADR-0014 amendment, decision 3). */
export const MAY_READ_ALERTS = {
  OR: [{ role: { not: "guardian" } }, { role: "guardian", permissions: { has: "alerts" } }],
} satisfies Prisma.ParentWhereInput;

export interface NotifyOptions {
  /** True for emergency SOS pushes (#1305 Item 10) that must bypass routine DigestPrefs push mute. */
  bypassPrefs?: boolean;
  /** Optional parent id to exclude from push fan-out (e.g. the owner who just deleted a child, #1129). */
  excludeParentId?: string;
  /** Parents who need no push because they saw every line of this summary (#1139). Never for a critical alert. */
  skipParentIds?: readonly string[];
  /** Send to these parents only, never to a guardian (#2031: the people the child saw named on the screen). */
  onlyParentIds?: readonly string[];
  /** #2088: a repeat of an alert no phone has fetched (`jobs/criticalRepush.ts`), to Android phones only. */
  repeat?: boolean;
}

export async function notifyParentsOfAlert(
  familyId: string,
  alert: AlertLike,
  childName?: string,
  options?: NotifyOptions,
): Promise<NotifyOutcome> {
  const outcome: NotifyOutcome = { recipients: 0, delivered: 0, pruned: 0, skipped: null };
  try {
    // Defensive: raiseAlert always passes the created row, but a caller with a mocked or failed
    // create must not turn into a TypeError in a fire-and-forget path (Antigravity review of #51).
    if (!alert) {
      logParentAlertOutcome({ recipients: 0, delivered: 0, stale: 0, pruned: 0, failed: 0, cleanup: "none", skipped: "severity" });
      return { ...outcome, skipped: "severity" };
    }
    if (!shouldPush(alert, minPushSeverity())) {
      logParentAlertOutcome({
        recipients: 0,
        delivered: 0,
        stale: 0,
        pruned: 0,
        failed: 0,
        cleanup: "none",
        skipped: "severity",
        category: alert.category,
        severity: alert.severity,
      });
      return { ...outcome, skipped: "severity" };
    }
    const providers = getPushProviders();
    if (providers.size === 0) {
      if (!warnedUnconfigured) {
        console.warn("[push] no provider configured (set FCM_SERVICE_ACCOUNT_JSON or APNS_*); parent push disabled");
        warnedUnconfigured = true;
      }
      logParentAlertOutcome({
        recipients: 0,
        delivered: 0,
        stale: 0,
        pruned: 0,
        failed: 0,
        cleanup: "none",
        skipped: "no_providers",
        category: alert.category,
        severity: alert.severity,
      });
      return { ...outcome, skipped: "no_providers" };
    }
    const metaRecord =
      typeof alert.metadata === "object" && alert.metadata !== null && !Array.isArray(alert.metadata)
        ? (alert.metadata as Record<string, unknown>)
        : null;
    const isCriticalTamperBypass =
      alert.category === "tamper" &&
      metaRecord !== null &&
      (metaRecord.type === "app_uninstalled" || metaRecord.accessibilityState === "enabled_but_not_bound");
    const bypassPrefs = options?.bypassPrefs === true || sosDeliveryId(alert) !== undefined || isCriticalTamperBypass;
    if (!bypassPrefs) {
      const prefs = await prisma.digestPrefs.findUnique({ where: { familyId } });
      if (prefs && prefs.pushEnabled === false) {
        logParentAlertOutcome({
          recipients: 0,
          delivered: 0,
          stale: 0,
          pruned: 0,
          failed: 0,
          cleanup: "none",
          skipped: "prefs",
          category: alert.category,
          severity: alert.severity,
        });
        return { ...outcome, skipped: "prefs" };
      }
    }

    // ADR-0014 amendment, decision 3: a guardian without `alerts` must not be pushed an alert either,
    // or the gate on `GET /v1/alerts` would be cosmetic — the push *is* the alert text on a lock
    // screen. Owners and co-parents are unaffected, which is why only guardians are filtered.
    const { parents, rawTokens } = await prisma.$transaction(
      async (tx) => {
        const without = [
          ...(options?.excludeParentId ? [options.excludeParentId] : []),
          ...(options?.skipParentIds ?? []),
        ];
        const eligibleParents = await tx.parent.findMany({
          where: {
            familyId,
            ...(without.length === 1 ? { id: { not: without[0] } } : without.length > 1 ? { id: { notIn: without } } : {}),
            ...(options?.onlyParentIds
              ? { AND: [{ id: { in: [...options.onlyParentIds] } }], role: { in: ["owner", "co-parent"] } }
              : MAY_READ_ALERTS),
          },
          select: { id: true, sessionVersion: true, notificationLevels: true },
        });
        const candidateTokens = eligibleParents.length === 0
          ? []
          : await tx.parentPushToken.findMany({
              where: { parentId: { in: eligibleParents.map((p) => p.id) } },
            });
        return { parents: eligibleParents, rawTokens: candidateTokens };
      },
      { isolationLevel: Prisma.TransactionIsolationLevel.RepeatableRead },
    );
    const minSessionVersionByParent = new Map(
      parents.map((p) => [p.id, typeof p.sessionVersion === "number" ? p.sessionVersion : 0]),
    );
    // Settings > Notifications: each parent's own level for this category. SOS and critical tamper bypass
    // it (always "alert"), like the family-wide mute above. `app_only` sends nothing to that parent: the
    // alert row is already written, so it still shows in the Alerts list and the unread badge.
    const levelByParent = new Map<string, NotificationLevel>(
      parents.map((p) => [
        p.id,
        bypassPrefs ? "alert" : levelFor((p as { notificationLevels?: unknown }).notificationLevels, alert.category),
      ]),
    );
    let appOnlyTokens = 0;
    const retired: Array<{ id: string; parentId: string; minVersion: number }> = [];
    const tokens = rawTokens.filter((row) => {
      const minVersion = minSessionVersionByParent.get(row.parentId);
      // Exclude any row whose parent is not in the eligible snapshot (never default a missing parent to version 0).
      if (minVersion === undefined) {
        return false;
      }
      const rowVersion = typeof (row as { sessionVersion?: unknown }).sessionVersion === "number"
        ? ((row as { sessionVersion: number }).sessionVersion)
        : 0;
      if (rowVersion < minVersion) {
        retired.push({ id: row.id, parentId: row.parentId, minVersion });
        return false;
      }
      if (options?.repeat && row.platform !== "android") return false;
      if (levelByParent.get(row.parentId) === "app_only") {
        appOnlyTokens += 1;
        return false;
      }
      return true;
    });
    if (retired.length > 0) {
      await prisma.parentPushToken.deleteMany({
        where: {
          OR: retired.map(({ id, parentId, minVersion }) => ({
            id,
            parentId,
            sessionVersion: { lt: minVersion },
          })),
        },
      }).catch(() => undefined);
    }
    if (tokens.length === 0) {
      const skipped = appOnlyTokens > 0 ? "prefs" : "no_tokens";
      logParentAlertOutcome({
        recipients: 0,
        delivered: 0,
        stale: 0,
        pruned: 0,
        failed: 0,
        cleanup: "none",
        skipped,
        category: alert.category,
        severity: alert.severity,
      });
      return { ...outcome, skipped };
    }

    outcome.recipients = tokens.length;
    const ringWindow = await reserveRingDismissalPush(familyId, alert);
    if (ringWindow.coalesced) {
      // #760: the ring-dismissal window is already open for this family, so this alert is deliberately not
      // pushed. Logged like every other skip in this function, so the new outcome log never loses a path.
      logParentAlertOutcome({
        recipients: outcome.recipients,
        delivered: 0,
        stale: 0,
        pruned: 0,
        failed: 0,
        cleanup: "none",
        skipped: "coalesced",
        category: alert.category,
        severity: alert.severity,
      });
      return { ...outcome, skipped: "coalesced" };
    }
    if (!options?.repeat) {
      await rememberUnreadCritical(alert, {
        familyId,
        bypassPrefs: options?.bypassPrefs,
        excludeParentId: options?.excludeParentId,
        onlyParentIds: options?.onlyParentIds,
      });
    }
    const dead: string[] = [];
    let failed = 0;
    const byPlatform = new Map<string, number>();
    for (const row of tokens) {
      const p = safePlatform(row.platform);
      byPlatform.set(p, (byPlatform.get(p) ?? 0) + 1);
    }
    const platforms = [...byPlatform.entries()]
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([platform, count]) => `${platform}:${count}`)
      .join(",");

    await Promise.all(
      tokens.map(async (t) => {
        const platformLabel = safePlatform(t.platform);
        const provider = providerFor(t.platform as PushPlatform, providers);
        if (!provider) {
          failed += 1;
          console.warn(`[push] parent alert send outcome=skipped platform=${platformLabel} errorClass=no_provider`);
          return;
        }
        // #410: per-platform, and never the alert's text. `childName` is deliberately unused here now.
        const message = buildParentAlertMessage(
          t.platform as PushPlatform,
          alert,
          process.env,
          levelByParent.get(t.parentId) ?? "alert",
        );
        try {
          const result = await sendPush(provider, t.token, message);
          if (result.ok) {
            outcome.delivered += 1;
            console.info(`[push] parent alert send outcome=sent platform=${platformLabel} provider=${provider.platform}`);
          } else if (result.invalidToken) {
            dead.push(t.id);
            const errorClass = classifyPushError(result);
            console.info(
              `[push] parent alert send outcome=stale platform=${platformLabel} provider=${provider.platform} errorClass=${errorClass}`,
            );
          } else {
            failed += 1;
            const errorClass = classifyPushError(result);
            console.warn(
              `[push] delivery failed platform=${platformLabel} provider=${provider.platform} errorClass=${errorClass}`,
            );
          }
        } catch (sendErr) {
          failed += 1;
          const errorClass = classifyPushError({ reason: sendErr instanceof Error ? sendErr.message : undefined });
          console.warn(
            `[push] delivery failed platform=${platformLabel} provider=${provider.platform} errorClass=${errorClass}`,
          );
        }
      }),
    );

    let cleanup: CleanupStatus = "none";
    if (dead.length > 0) {
      try {
        const deleted = await prisma.parentPushToken.deleteMany({ where: { id: { in: dead } } });
        outcome.pruned = typeof deleted?.count === "number" ? deleted.count : 0;
        cleanup = "ok";
      } catch {
        outcome.pruned = 0;
        cleanup = "failed";
        console.error("[push] parent alert cleanup failed errorClass=cleanup_failed");
      }
    }
    // #760: a ring-dismissal push reserved a window. If nothing reached a parent, give it back so the
    // next alert is not swallowed by a reservation that never delivered.
    if (outcome.delivered === 0 && ringWindow.reservation) {
      await releaseRingDismissalPush(ringWindow.reservation);
    }

    logParentAlertOutcome({
      recipients: outcome.recipients,
      delivered: outcome.delivered,
      stale: dead.length,
      pruned: outcome.pruned,
      failed,
      cleanup,
      skipped: "none",
      category: alert.category,
      severity: alert.severity,
      platforms,
    });
    return outcome;
  } catch (err) {
    const errorClass = classifyPushError({ reason: err instanceof Error ? err.message : undefined });
    console.error(`[push] notifyParentsOfAlert failed errorClass=${errorClass}`);
    logParentAlertOutcome({
      recipients: outcome.recipients,
      delivered: outcome.delivered,
      stale: 0,
      pruned: outcome.pruned,
      failed: 0,
      cleanup: "none",
      skipped: "error",
      category: alert?.category,
      severity: alert?.severity,
    });
    return outcome;
  }
}

/* ───────────────────────── the child device wake (#319) ───────────────────────── */

/**
 * The message one command wakes a device with. Only an iPhone `ring` is the visible alert — every
 * other command, and every command on Android (including `ring`, whose agent shows its own alarm
 * UI from the queue row), stays the background wake of #319.
 */
function buildDeviceMessageForCommand(platform: string | null | undefined, commandType?: string): PushMessage {
  if (platform === "ios" && commandType === "ring") return buildDeviceRingMessage();
  return buildDeviceWakeMessage();
}

export interface WakeOutcome {
  delivered: number;
  clearedToken: boolean;
  /** `collected`: a rule change on an iPhone whose push goes out with others in a moment (`rule-wake.ts`). */
  skipped: "no_providers" | "no_token" | "unsupported_platform" | "collected" | null;
}

/**
 * Wake one child device. Never throws: the command row is already committed and published when this
 * runs, and a push outage must not fail a parent's command.
 *
 * [#673] The Flip4 run of 12 Nov timed a `resume_internet` at 52.4 s and the API log held no line for
 * any wake it had sent, so a push that was never sent could not be told from one FCM delivered late.
 * Every attempt now writes one info line with the command id, FCM's message id (or the error) and the
 * priority used; a wake that never left is a line too, because "no line" kept two meanings.
 *
 * A token the provider reports as dead is cleared from the row (`UNREGISTERED` / 404 / invalid), which
 * is the only place a device token is ever removed — the agent re-registers on its next `onNewToken`
 * or poll tick.
 */
export async function notifyDeviceWake(deviceId: string, commandId?: string, commandType?: string): Promise<WakeOutcome> {
  const outcome: WakeOutcome = { delivered: 0, clearedToken: false, skipped: null };
  // The command id and the device are on every line this call can write, so the fields live once.
  const tag = `[push] device wake command=${commandId ?? "none"} device=${deviceId}`;
  try {
    const providers = getPushProviders();
    if (providers.size === 0) {
      // Deliberately no per-call line: this is a process-wide configuration fact, and the warning
      // below already says it once. There is no device-level "did it go out" question to answer.
      if (!warnedUnconfigured) {
        console.warn("[push] no provider configured (set FCM_SERVICE_ACCOUNT_JSON or APNS_*); device wake disabled");
        warnedUnconfigured = true;
      }
      return { ...outcome, skipped: "no_providers" };
    }
    const device = await prisma.device.findUnique({
      where: { id: deviceId },
      select: {
        id: true,
        pushToken: true,
        platform: true,
        status: true,
        childId: true,
        model: true,
        displayName: true,
        child: { select: { familyId: true, displayName: true } },
      },
    });
    if (!device?.pushToken) {
      console.info(`${tag} skipped skip=no_token`);
      return { ...outcome, skipped: "no_token" };
    }
    const provider = deviceWakeProviderFor(device.platform as PushPlatform, providers);
    if (!provider) {
      console.info(`${tag} skipped skip=unsupported_platform`);
      return { ...outcome, skipped: "unsupported_platform" };
    }

    const message = buildDeviceMessageForCommand(device.platform, commandType);
    const result = await sendPush(provider, device.pushToken, message);
    const sent = `provider=${provider.platform} priority=${message.priority}`;
    if (result.ok) {
      console.info(`${tag} sent ${sent} messageId=${result.messageId ?? "unreported"}`);
      return { ...outcome, delivered: 1 };
    }
    if (result.invalidToken) {
      // Compare-and-clear (Claude's #323 review). Clearing by id alone would erase a token that
      // rotated while this send was in flight: onNewToken uploads the new one, this stale send comes
      // back UNREGISTERED, and the blanket clear then wipes the *new* token — which the agent never
      // re-uploads, because PushTokenUploadPolicy sees stored == uploaded. Push to that phone would be
      // dead until the next rotation, with no error anywhere. The `pushToken` condition also means a
      // device deleted mid-send is a no-op instead of a throw inside this try.
      const isUnregistered =
        classifyPushError(result) === "unregistered" &&
        Boolean(device.childId) &&
        Boolean(device.child?.familyId);

      if (isUnregistered) {
        // #1305 Item 23 (Codex 7315246535): clear the token, mark the device offline, and persist
        // the critical parent alert inside ONE atomic transaction. If the alert insert fails
        // transiently, the transaction rolls back so `pushToken` stays intact and the next wake or
        // probe retries cleanly without silently dropping the alert.
        const { storeAppUninstalledAlert, tokenFingerprint } = await import("../uninstallAlert.js");
        const owner = { deviceId, childId: device.childId, familyId: device.child!.familyId };
        const txResult = await prisma.$transaction(async (tx) => {
          // The device's family and child first, as every writer does. Gone meanwhile: nothing to clear or tell.
          if (!(await lockDeviceWithOwner(tx, owner))) {
            return { cleared: false, dispatch: null as null | (() => Promise<void>) };
          }
          const cleared = await tx.device.updateMany({
            where: { id: deviceId, pushToken: device.pushToken },
            data: { pushToken: null, status: "offline" },
          });
          if (cleared.count === 0) {
            return { cleared: false, dispatch: null as null | (() => Promise<void>) };
          }
          const stored = await storeAppUninstalledAlert(
            {
              deviceId,
              childId: device.childId,
              familyId: device.child!.familyId,
              childName: device.child!.displayName ?? "your child",
              model: deviceDisplayName(device, "device"),
              signal: "push_unregistered",
              discriminator: tokenFingerprint(device.pushToken!),
            },
            tx,
          );
          return { cleared: true, dispatch: stored.dispatch };
        });
        console.info(`${tag} failed ${sent} reason=${result.reason} tokenCleared=${txResult.cleared}`);
        if (txResult.dispatch) {
          await txResult.dispatch().catch(() => undefined);
        }
        return { ...outcome, clearedToken: txResult.cleared };
      }

      const cleared = await prisma.device.updateMany({
        where: { id: deviceId, pushToken: device.pushToken },
        data: { pushToken: null },
      });
      console.info(`${tag} failed ${sent} reason=${result.reason} tokenCleared=${cleared.count > 0}`);
      return { ...outcome, clearedToken: cleared.count > 0 };
    }
    console.info(`${tag} failed ${sent} reason=${result.reason}`);
    return outcome;
  } catch (err) {
    console.error(`${tag} threw`, err);
    return outcome;
  }
}

/** The wake of one queued command: at once, except that rule changes on an iPhone are collected first. */
export async function wakeForCommand(deviceId: string, commandId?: string, commandType?: string): Promise<WakeOutcome> {
  const send = () => notifyDeviceWake(deviceId, commandId, commandType);
  if (commandType === "rules_updated" && (await collectRuleWake(deviceId, send))) {
    return { delivered: 0, clearedToken: false, skipped: "collected" };
  }
  return send();
}

/**
 * Test seam: swap the wake sender so a command-path test can assert the fan-out without a provider.
 * Production leaves it as [wakeForCommand]. The second argument is the command id (#673): a fake may
 * ignore it, and the wake log is where it is used. The third argument is the command type (#750):
 * only an iOS `ring` becomes a visible alert.
 */
let deviceWakeSender: (deviceId: string, commandId?: string, commandType?: string) => Promise<WakeOutcome> = wakeForCommand;

export function setDeviceWakeSender(fn: ((deviceId: string, commandId?: string, commandType?: string) => Promise<WakeOutcome>) | null): void {
  deviceWakeSender = fn ?? wakeForCommand;
}

export function getDeviceWakeSender(): (deviceId: string, commandId?: string, commandType?: string) => Promise<WakeOutcome> {
  return deviceWakeSender;
}

/**
 * Fire-and-forget wake from a synchronous-ish path. The invocation happens **synchronously** (so a
 * test can observe it), the promise is detached (so a slow Google round trip never delays a parent's
 * command), and a rejection is swallowed because `notifyDeviceWake` already logs its own failures.
 *
 * [commandId] is the `DeviceCommand` row this wake is for, carried only so the log line can name it
 * (#673). It is not part of the push: the payload stays `{ "w": "1" }`.
 */
export function wakeDeviceDetached(deviceId: string, commandId?: string, commandType?: string): void {
  try {
    void deviceWakeSender(deviceId, commandId, commandType).catch(() => undefined);
  } catch {
    /* a sender that throws synchronously is not allowed to fail the caller */
  }
}

export interface RevokedDeviceWakeTarget {
  id: string;
  pushToken?: string | null;
  platform?: string | null;
}

/**
 * Wake a device whose DB row has ALREADY been deleted and revoked (`DELETE /v1/devices/:id` or
 * `eraseChildData`, #1129). Uses the push token captured before the delete so the phone drains
 * immediately, receives `401 device_revoked`, and completes its local unlink without waiting for
 * the next 15-30 minute periodic WorkManager poll. Never writes back to `prisma.device` because
 * the row is already gone.
 */
export async function notifyRevokedDeviceWake(target: RevokedDeviceWakeTarget): Promise<WakeOutcome> {
  const outcome: WakeOutcome = { delivered: 0, clearedToken: false, skipped: null };
  const tag = `[push] device wake command=device_revoked device=${target.id}`;
  try {
    const providers = getPushProviders();
    if (providers.size === 0) {
      if (!warnedUnconfigured) {
        console.warn("[push] no provider configured (set FCM_SERVICE_ACCOUNT_JSON or APNS_*); device wake disabled");
        warnedUnconfigured = true;
      }
      return { ...outcome, skipped: "no_providers" };
    }
    if (!target.pushToken) {
      console.info(`${tag} skipped skip=no_token`);
      return { ...outcome, skipped: "no_token" };
    }
    const provider = deviceWakeProviderFor((target.platform ?? "android") as PushPlatform, providers);
    if (!provider) {
      console.info(`${tag} skipped skip=unsupported_platform`);
      return { ...outcome, skipped: "unsupported_platform" };
    }
    const message = buildDeviceWakeMessage();
    const result = await sendPush(provider, target.pushToken, message);
    const sent = `provider=${provider.platform} priority=${message.priority}`;
    if (result.ok) {
      console.info(`${tag} sent ${sent} messageId=${result.messageId ?? "unreported"}`);
      return { ...outcome, delivered: 1 };
    }
    console.info(`${tag} failed ${sent} reason=${result.reason}`);
    return outcome;
  } catch (err) {
    console.error(`${tag} threw`, err);
    return outcome;
  }
}

let revokedDeviceWakeSender: (target: RevokedDeviceWakeTarget) => Promise<WakeOutcome> = notifyRevokedDeviceWake;

export function setRevokedDeviceWakeSender(
  fn: ((target: RevokedDeviceWakeTarget) => Promise<WakeOutcome>) | null,
): void {
  revokedDeviceWakeSender = fn ?? notifyRevokedDeviceWake;
}

export function getRevokedDeviceWakeSender(): (target: RevokedDeviceWakeTarget) => Promise<WakeOutcome> {
  return revokedDeviceWakeSender;
}

export function wakeRevokedDeviceDetached(target: RevokedDeviceWakeTarget): void {
  try {
    void revokedDeviceWakeSender(target).catch(() => undefined);
  } catch {
    /* best-effort wake must never fail a completed revocation */
  }
  void planSecondRemovalWake(target).catch((err) =>
    console.warn("[push] second removal wake not planned", err instanceof Error ? err.name : "unknown"));
}
