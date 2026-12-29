import { z } from "zod";

/**
 * Parent notification levels (#NOTIFY-LEVELS, Karim 3 Dec 2026, for the Monday 7 Dec test).
 *
 * Each parent chooses, per alert category, how their own phone is told about a new alert:
 *
 * - `alert`    — today's behaviour: a notification with sound that shows on the lock screen.
 * - `quiet`    — a notification with no sound and no banner. iOS gets APNs `interruption-level: passive`
 *                (notification list only, the screen does not light up); on Android the app posts it on its
 *                low-importance channel after reading this parent's levels from `GET /v1/me/notification-levels`.
 * - `app_only` — no push at all. The alert is still written, still counted in the unread badge and still
 *                listed in the app's Alerts tab. **No level ever drops an alert**: in a child-safety app a
 *                setting that hides a self-harm or grooming alert from the list is the wrong failure.
 *
 * The level is per parent (each parent's own phone), stored on `Parent.notificationLevels` as a JSON map
 * `{ <category>: <level> }`. A category with no entry is `alert`, so every existing parent keeps exactly
 * today's behaviour until they change something.
 *
 * SOS and tamper are locked to `alert`: they always wake the parent (the same rule as `shouldPush` and the
 * SOS / critical-tamper prefs bypass in `notify.ts`). The API refuses a write that tries to change them.
 */

export const NOTIFICATION_LEVELS = ["alert", "quiet", "app_only"] as const;
export type NotificationLevel = (typeof NOTIFICATION_LEVELS)[number];

/** Categories that always notify with sound and can never be lowered. */
export const LOCKED_NOTIFICATION_CATEGORIES = ["sos", "tamper", "device_pin_reset"] as const;

/**
 * The categories a parent can set, in the order the app shows them (most serious first). These are the
 * categories the server raises today (routes/alerts.ts internal schema plus the server-written ones such as
 * `social_concern`, `gaming_chat`, `device_restarted`, `child_deleted`).
 */
export const NOTIFICATION_CATEGORIES = [
  "sos",
  "tamper",
  "self_harm",
  "helpline_visit",
  "grooming",
  "cyberbullying",
  "ai_concern",
  "social_concern",
  "gaming_chat",
  "unknown_contact",
  "web_threat",
  "suggestive_site",
  "app_blocked",
  "install_request",
  "app_first_used",
  "update_declined",
  "vpn_detected",
  "screen_time_exceeded",
  "geofence",
  "device_restarted",
  "child_deleted",
] as const;
export type NotificationCategory = (typeof NOTIFICATION_CATEGORIES)[number];

const CATEGORY_SET: ReadonlySet<string> = new Set(NOTIFICATION_CATEGORIES);
const LOCKED_SET: ReadonlySet<string> = new Set(LOCKED_NOTIFICATION_CATEGORIES);
const LEVEL_SET: ReadonlySet<string> = new Set(NOTIFICATION_LEVELS);

export function isLockedCategory(category: string): boolean {
  return LOCKED_SET.has(category);
}

/**
 * The level that applies to [category] for a parent whose stored map is [stored]. Anything unreadable
 * (a null column, an array, an unknown level string) reads as `alert` — the safe direction is "tell the
 * parent", never "stay silent".
 */
export function levelFor(stored: unknown, category: string): NotificationLevel {
  if (isLockedCategory(category)) return "alert";
  if (typeof stored !== "object" || stored === null || Array.isArray(stored)) return "alert";
  const value = (stored as Record<string, unknown>)[category];
  return typeof value === "string" && LEVEL_SET.has(value) ? (value as NotificationLevel) : "alert";
}

/** The full map the app shows: every known category with its effective level. */
export function effectiveLevels(stored: unknown): Record<NotificationCategory, NotificationLevel> {
  const out = {} as Record<NotificationCategory, NotificationLevel>;
  for (const category of NOTIFICATION_CATEGORIES) out[category] = levelFor(stored, category);
  return out;
}

/**
 * A write: a partial map of known, unlocked categories to levels. Unknown categories are refused (400) so a
 * typo cannot silently store a key nothing reads; locked categories are refused so the app cannot be the
 * thing that silences an SOS.
 */
export const NotificationLevelsWriteSchema = z.object({
  levels: z
    .record(z.enum(NOTIFICATION_LEVELS))
    .refine((map) => Object.keys(map).length > 0 && Object.keys(map).length <= NOTIFICATION_CATEGORIES.length, {
      message: "levels must name at least one category",
    })
    .refine((map) => Object.keys(map).every((category) => CATEGORY_SET.has(category)), {
      message: "unknown category",
    })
    .refine((map) => Object.keys(map).every((category) => !LOCKED_SET.has(category)), {
      message: "locked category",
    }),
});

/** Merge a validated write into the stored map, keeping only known, unlocked, non-default entries. */
export function mergeLevels(stored: unknown, write: Record<string, NotificationLevel>): Record<string, NotificationLevel> {
  const merged: Record<string, NotificationLevel> = {};
  for (const category of NOTIFICATION_CATEGORIES) {
    if (isLockedCategory(category)) continue;
    const level = category in write ? write[category] : levelFor(stored, category);
    // `alert` is the default: storing it would only make the row longer.
    if (level !== "alert") merged[category] = level;
  }
  return merged;
}

/**
 * Categories this write turns back on from `app_only` (to `alert` or `quiet`). Alerts created while such a
 * category was "in the app only" got no push; the Android catch-up must not post them later (ADR-0058).
 */
export function reenabledCategories(stored: unknown, write: Record<string, NotificationLevel>): string[] {
  return Object.keys(write).filter(
    (category) =>
      (NOTIFICATION_CATEGORIES as readonly string[]).includes(category) &&
      !isLockedCategory(category) &&
      levelFor(stored, category) === "app_only" &&
      write[category] !== "app_only",
  );
}

/** The readable `{category: ISO time}` entries of a stored "on since" map; anything else is dropped. */
export function readOnSince(stored: unknown): Record<string, string> {
  const out: Record<string, string> = {};
  if (!stored || typeof stored !== "object" || Array.isArray(stored)) return out;
  for (const [category, value] of Object.entries(stored as Record<string, unknown>)) {
    if (!(NOTIFICATION_CATEGORIES as readonly string[]).includes(category) || isLockedCategory(category)) continue;
    if (typeof value === "string" && !Number.isNaN(Date.parse(value))) out[category] = value;
  }
  return out;
}

/** Stamps `now` on every category this write turns back on. */
export function stampOnSince(
  storedOnSince: unknown,
  storedLevels: unknown,
  write: Record<string, NotificationLevel>,
  now: Date,
): Record<string, string> {
  const next = readOnSince(storedOnSince);
  for (const category of reenabledCategories(storedLevels, write)) next[category] = now.toISOString();
  return next;
}
