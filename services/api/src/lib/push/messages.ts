import { isDeepStrictEqual } from "node:util";
import {
  FAMILY_WAIT_PUSHES, MFA_RESET_PUSHES, SUPPORTED_EMAIL_LOCALES, familyWaitShortText, mfaResetPushText,
  type FamilyWaitPushAbout, type Locale, type MfaResetPushAbout,
} from "../email/templates.js";
import type { NotificationLevel } from "../notificationLevels.js";
import type { PushMessage, PushPlatform } from "./types.js";

/**
 * Every message OSRA may push, built here and nowhere else. No database and no network, so the push sender
 * (src/egress/sender.ts) can compare what the API asks for with this list and refuse the rest. A new message must
 * also be added to knownMessage below. Until then no environment sends it (sendPush in notify.ts), and the tests fail.
 */

interface AlertIdentity {
  category: string;
  metadata?: unknown;
}

const GROUPED_DELIVERY_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/**
 * The parent alert message for one platform (#410, decision 1 and 2).
 *
 * **No alert content leaves the server in a parent push, on any platform.** The app already fetches
 * `/v1/alerts` and builds the notification locally (#395), and a payload carrying `<child name>: <title>`
 * plus the alert body would put a child's name and their search or video title through Google and Apple —
 * which is what the Flip4 run caught as a second, duplicate notification.
 *
 * - **Android**: `dataOnly`, `{ w: "1" }` and nothing else, `HIGH` priority because the app has to wake to
 *   fetch, and a constant collapse key because one wake reads every unseen alert.
 * - **iOS**: a visible alert built from localization keys, plus `content-available`. The bundle decides
 *   the words. For grouped social deliveries, the content-free `g` marker selects native presentation,
 *   and an opaque UUID lets APNs collapse retries of that delivery independently of the display thread.
 *
 * The child-device wake keeps its own builder: it must never display anything, which is a different rule.
 */
export function apnsCriticalAlertsEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return (env.APNS_CRITICAL_ALERTS_ENABLED ?? "").trim().toLowerCase() === "true";
}

export function buildParentAlertMessage(
  platform: PushPlatform,
  alert?: AlertIdentity,
  env: NodeJS.ProcessEnv = process.env,
  level: NotificationLevel = "alert",
): PushMessage {
  const data = { w: "1" };
  const sosId = sosDeliveryId(alert);
  if (sosId) {
    // #1305 Item 10 + #410: content-free SOS delivery carrying only opaque marker `s: "1"` and a
    // server-issued v4 UUID collapse id (never `alert.id`, child name, or literal "SOS").
    const sosData = { ...data, s: "1" };
    if (platform === "ios") {
      return {
        data: sosData,
        locKeys: { titleKey: "PUSH_ALERT_TITLE", bodyKey: "PUSH_ALERT_BODY" },
        priority: "high",
        interruptionLevel: apnsCriticalAlertsEnabled(env) ? "critical" : "time-sensitive",
        collapseKey: SOS_THREAD_KEY,
        threadId: SOS_THREAD_KEY,
        apnsCollapseId: sosId,
      };
    }
    return {
      data: sosData,
      dataOnly: true,
      priority: "high",
      collapseKey: SOS_THREAD_KEY,
      threadId: SOS_THREAD_KEY,
    };
  }
  if (platform === "ios") {
    const deliveryId = groupedDeliveryId(alert);
    return {
      data: deliveryId ? { ...data, g: "1" } : data,
      locKeys: { titleKey: "PUSH_ALERT_TITLE", bodyKey: "PUSH_ALERT_BODY" },
      priority: "high",
      // Settings > Notifications "Quiet": no sound, no banner, Notification Centre only. On Android the app
      // decides from its own copy of the levels, because one collapsed wake can carry alerts of several
      // categories (PARENT_WAKE_COLLAPSE_KEY), so a per-message marker would be wrong for the others.
      ...(level === "quiet" ? { interruptionLevel: "passive" as const } : {}),
      collapseKey: PARENT_WAKE_COLLAPSE_KEY,
      threadId: PARENT_WAKE_COLLAPSE_KEY,
      ...(deliveryId ? { apnsCollapseId: deliveryId } : {}),
    };
  }
  return { data, dataOnly: true, priority: "high", collapseKey: PARENT_WAKE_COLLAPSE_KEY, threadId: PARENT_WAKE_COLLAPSE_KEY };
}

export function sosDeliveryId(alert: AlertIdentity | undefined): string | undefined {
  if (alert?.category !== "sos") return undefined;
  const metadata = alert.metadata;
  if (typeof metadata !== "object" || metadata === null || Array.isArray(metadata)) return undefined;
  const { sosDeliveryId: id, sosDeliverySeq: seq } = metadata as Record<string, unknown>;
  if (typeof seq !== "number" || !Number.isSafeInteger(seq) || seq < 1) {
    return undefined;
  }
  return typeof id === "string" && id.length === 36 && GROUPED_DELIVERY_ID.test(id) ? id : undefined;
}

function groupedDeliveryId(alert: AlertIdentity | undefined): string | undefined {
  if (alert?.category !== "social_concern" && alert?.category !== "gaming_chat") return undefined;
  const metadata = alert.metadata;
  if (typeof metadata !== "object" || metadata === null || Array.isArray(metadata)) return undefined;
  const { pushDeliveryId, pushDeliverySeq } = metadata as Record<string, unknown>;
  if (typeof pushDeliverySeq !== "number" || !Number.isSafeInteger(pushDeliverySeq) || pushDeliverySeq < 1) {
    return undefined;
  }
  // Only server-issued v4 UUIDs fit this contract. They are opaque, ASCII and within the APNs limit.
  return typeof pushDeliveryId === "string" && pushDeliveryId.length === 36 && GROUPED_DELIVERY_ID.test(pushDeliveryId)
    ? pushDeliveryId
    : undefined;
}

/** One constant key: every unseen alert is read by the same wake, so a second pending wake is redundant. */
export const PARENT_WAKE_COLLAPSE_KEY = "osra-wake";

/** Separate thread/collapse key for persistent SOS alerts (#1305 Item 10). */
export const SOS_THREAD_KEY = "osra-sos";

/**
 * A push to a child device is a **wake-up only** (Claude's Decision 2, issue #319, 2026-10-23). The
 * message carries no command type, no payload and no ids — just "there is something to fetch" — and
 * the agent then drains `GET /v1/devices/:id/commands` over its own authenticated channel, acking as
 * it always has.
 *
 * **Why the push carries nothing:** Google (and anyone holding a stale or misdirected token) must not
 * see command content. `show_reset_code` carries a parent's reset code; a `locate_now` request carries
 * the timing of a family's day. A wake-up leaks neither, and the same idempotent ack path serves both
 * poll and push, so there is only one way a command ever takes effect.
 *
 * The literal is `{ "w": "1" }` — deliberately **not** a `type` field (Claude's ruling, 2026-10-23,
 * replacing the looser `{type:"wake"}` in his earlier note). An agent built before the #322 client
 * change reads `msg.data["type"] ?: return` and then hands the value to `CommandDispatcher`, which
 * would log "refusing unknown command type 'wake'". With `w` it returns at the `?:` and does nothing,
 * so a pre-#322 agent treats a wake as the no-op it should be.
 *
 * The current client asserts that it reads nothing from the data map at all (apps/child-android,
 * `PushWakeHandlerTest`), so this value can change for an up-to-date agent without touching it; it
 * exists so an operator reading logs or a captured packet can tell a wake from an alert.
 */
export const DEVICE_WAKE_DATA: Readonly<Record<string, string>> = Object.freeze({ w: "1" });

/** The one message shape a child device may receive. Exported so a test can assert it has no command fields. */
export function buildDeviceWakeMessage(): PushMessage {
  return {
    data: { ...DEVICE_WAKE_DATA },
    // Collapse key: ten commands in a second must cost one wake-up, because the agent drains the
    // whole queue on the first one. Nothing about the command is in the key — it is the word "wake".
    threadId: "wake",
    priority: "high",
    dataOnly: true,
  };
}

/**
 * One constant key for the iOS ring alert (#750): every ring of one device replaces the previous
 * ring on the lock screen. There is deliberately no command id in it — nothing about the command
 * may reach Apple, and APNs scopes a collapse id to one device token anyway.
 */
export const DEVICE_RING_COLLAPSE_KEY = "osra-ring";

/**
 * The iOS `ring` alert (#750), the one device push that is visible. A physical-device row proved a
 * priority-5 background push does not wake a locked/suspended/force-quit iPhone, so the ring goes
 * as a `time-sensitive` alert at high priority. The words come from the child bundle's
 * localization keys (`ring_notification_title` / `ring_notification_body`), so no OSRA text, no
 * command id, no child data and no wake marker travel in the payload — the notification extension
 * on the phone re-arms the ring from the durable command row the enqueue already wrote.
 */
export function buildDeviceRingMessage(): PushMessage {
  return {
    data: {},
    locKeys: { titleKey: "ring_notification_title", bodyKey: "ring_notification_body" },
    priority: "high",
    threadId: DEVICE_RING_COLLAPSE_KEY,
    collapseKey: DEVICE_RING_COLLAPSE_KEY,
    interruptionLevel: "time-sensitive",
    deviceTarget: true,
    // #760 redesign: the bundled `ring.wav` is shipped in the iOS app bundle and played by the
    // time-sensitive notification, so the alert is audible even before the app opens.
    sound: "ring.wav",
  };
}

/** One key, so a later message about the same reset takes the place of the one before. */
const ACCOUNT_KEY = "osra-account";

/** A reset of two-step verification (ADR-0031, decision 4): finished, fixed text. mfaResetPush.ts says why it isn't a wake. */
export function buildResetPushMessage(about: MfaResetPushAbout, locale: Locale): PushMessage {
  return { ...mfaResetPushText(about, locale), data: {}, priority: "high", collapseKey: ACCOUNT_KEY, threadId: ACCOUNT_KEY };
}

/** A family that is deleted after seven days (#2400). Finished text too: at the end there is no account left to fetch anything with. */
export function buildFamilyWaitPushMessage(about: FamilyWaitPushAbout, locale: Locale): PushMessage {
  return { title: "OSRA", body: familyWaitShortText(about, locale), data: {}, priority: "high", collapseKey: ACCOUNT_KEY, threadId: ACCOUNT_KEY };
}

/**
 * The message from this file that [claimed] equals, or null. The sender sends the copy it built itself. The only free
 * value is a delivery id, and only in the shape of a UUID. The API's own words, names or fields never match.
 */
export function knownMessage(platform: PushPlatform, claimed: unknown): PushMessage | null {
  const id = (claimed as { apnsCollapseId?: unknown } | null)?.apnsCollapseId;
  const known: PushMessage[] = [buildDeviceWakeMessage()];
  if (platform === "ios") known.push(buildDeviceRingMessage());
  else {
    // A parent's token is an FCM token on an iPhone too, so both shapes travel through Google.
    const sos = (deliveryId: string) => ({ category: "sos", metadata: { sosDeliveryId: deliveryId, sosDeliverySeq: 1 } });
    known.push(
      buildParentAlertMessage("android"),
      buildParentAlertMessage("android", sos("00000000-0000-4000-8000-000000000000")), // the id is not in this message
      buildParentAlertMessage("ios"),
      buildParentAlertMessage("ios", undefined, {}, "quiet"),
      ...MFA_RESET_PUSHES.flatMap((about) => (["both", ...SUPPORTED_EMAIL_LOCALES] as const).map((locale) => buildResetPushMessage(about, locale))),
      ...FAMILY_WAIT_PUSHES.flatMap((about) => (["both", ...SUPPORTED_EMAIL_LOCALES] as const).map((locale) => buildFamilyWaitPushMessage(about, locale))),
    );
    if (typeof id === "string") {
      const grouped = { category: "social_concern", metadata: { pushDeliveryId: id, pushDeliverySeq: 1 } };
      known.push(
        buildParentAlertMessage("ios", grouped),
        buildParentAlertMessage("ios", grouped, {}, "quiet"),
        buildParentAlertMessage("ios", sos(id), {}),
        buildParentAlertMessage("ios", sos(id), { APNS_CRITICAL_ALERTS_ENABLED: "true" }),
      );
    }
  }
  return known.find((message) => isDeepStrictEqual(message, claimed)) ?? null;
}
