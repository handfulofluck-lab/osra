import { z } from "zod";

/**
 * ADR-0076 (#1981): optional checks of incoming message previews.
 *
 * Two switches, both off until a parent turns them on: one on the family, and one per child and app. A preview
 * is admitted only when the family value is literally `true` and the child's map holds a literal `true` for that
 * app. Anything missing, malformed or unknown is off. Active consent is checked separately by the caller.
 */

/** The apps a preview switch exists for. Same keys as `MonitoredApps.APP_KEYS` on Android. */
export const INCOMING_PREVIEW_APPS = [
  "whatsapp", "instagram", "tiktok", "snapchat", "twitter", "discord", "roblox",
  "line", "youtube", "telegram", "reddit", "messenger", "facebook", "facebook_lite",
] as const;
export type IncomingPreviewApp = (typeof INCOMING_PREVIEW_APPS)[number];

/** The reason a refused preview upload carries. It is permanent: the phone deletes the row and never retries it. */
export const INCOMING_PREVIEWS_OFF = "incoming_previews_off";

export type IncomingPreviewMap = Partial<Record<IncomingPreviewApp, boolean>>;

/** What a rules save may carry. An app without a switch is refused, so a parent never sees a choice that does nothing. */
export const IncomingPreviewMapSchema = z.object(
  Object.fromEntries(INCOMING_PREVIEW_APPS.map((app) => [app, z.boolean().optional()])) as Record<
    IncomingPreviewApp,
    z.ZodOptional<z.ZodBoolean>
  >,
).strict();

/** The family switch: an explicit value, and the family version the parent was looking at. */
export const FamilyIncomingPreviewsSchema = z
  .object({
    incomingPreviewsEnabled: z.boolean(),
    incomingPreviewsVersion: z.number().int().min(0),
  })
  .strict();

export interface FamilyPreviewState {
  incomingPreviewsEnabled: boolean;
  incomingPreviewsVersion: number;
}

export const FAMILY_PREVIEW_SELECT = { incomingPreviewsEnabled: true, incomingPreviewsVersion: true } as const;

/** The stored family value. A missing row or a value that is not literally `true` is off. */
export function familyPreviewState(family: unknown): FamilyPreviewState {
  const row = (family ?? {}) as Partial<Record<keyof FamilyPreviewState, unknown>>;
  const version = row.incomingPreviewsVersion;
  return {
    incomingPreviewsEnabled: row.incomingPreviewsEnabled === true,
    incomingPreviewsVersion: typeof version === "number" && Number.isSafeInteger(version) && version >= 0 ? version : 0,
  };
}

/** The stored child map, reduced to supported apps with real booleans. */
export function readPreviewMap(raw: unknown): IncomingPreviewMap {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return {};
  const out: IncomingPreviewMap = {};
  for (const app of INCOMING_PREVIEW_APPS) {
    if (!Object.hasOwn(raw, app)) continue;
    const value = (raw as Record<string, unknown>)[app];
    if (typeof value === "boolean") out[app] = value;
  }
  return out;
}

/** True only when both switches are on for this app. */
export function incomingPreviewAllowed(family: unknown, map: unknown, appName: string): boolean {
  if (!familyPreviewState(family).incomingPreviewsEnabled) return false;
  const trimmed = appName.trim().toLowerCase();
  const key = trimmed === "x" ? "twitter" : trimmed;
  return (readPreviewMap(map) as Record<string, boolean | undefined>)[key] === true;
}

/**
 * Whether the preview switches decide this upload.
 *
 * OSRA Kids Full checks notifications under its own rules, and those must not change. The edition is the one stored
 * on the device record. The request's own client line may only add the check, never remove it: a phone stored as
 * Full or with no edition that calls itself `play` is held to the switches, and a phone stored as `play` stays held
 * to them whatever the request says.
 */
export function previewSwitchesApply(input: {
  source: string | undefined;
  storedFlavour: string | null | undefined;
  requestFlavour: string | null | undefined;
}): boolean {
  if (input.source !== "notification") return false;
  return input.storedFlavour === "play" || input.requestFlavour === "play";
}

/** The apps a save turns on: requested `true` where the stored value is not `true`. */
export function newlyEnabledApps(requested: IncomingPreviewMap, stored: IncomingPreviewMap): IncomingPreviewApp[] {
  return INCOMING_PREVIEW_APPS.filter((app) => requested[app] === true && stored[app] !== true);
}

/** True when a save would change what is on. An absent app is off, so an explicit `false` for it changes nothing. */
export function changesPreviews(requested: IncomingPreviewMap, stored: IncomingPreviewMap): boolean {
  return INCOMING_PREVIEW_APPS.some((app) => requested[app] !== undefined && requested[app] !== (stored[app] ?? false));
}

export type PreviewSaveRefusal = { status: 400 | 409; body: Record<string, unknown> };

/**
 * The rule for a child save that carries the map. The caller has already compared `expectedRulesVersion`.
 *
 * Turning an app **on** must name the family version the parent saw, and the family switch must be on now. So an
 * old screen cannot switch an app on after another adult turned the feature off, even if it was turned back on
 * since. Turning an app off needs neither, only the rules version.
 *
 * A save that repeats the stored switches needs no version at all: a client that sends back the whole rules object
 * it read must keep working, whether or not it knows this feature.
 */
export function previewSaveRefusal(input: {
  requested: IncomingPreviewMap;
  stored: IncomingPreviewMap;
  expectedRulesVersion: number | undefined;
  expectedFamilyVersion: number | undefined;
  family: FamilyPreviewState;
}): PreviewSaveRefusal | null {
  if (!changesPreviews(input.requested, input.stored)) return null;
  if (input.expectedRulesVersion === undefined) return { status: 400, body: { error: "rules_version_required" } };
  if (newlyEnabledApps(input.requested, input.stored).length === 0) return null;
  if (input.expectedFamilyVersion === undefined) {
    return { status: 400, body: { error: "incoming_previews_version_required" } };
  }
  if (input.expectedFamilyVersion !== input.family.incomingPreviewsVersion) {
    return { status: 409, body: { error: "incoming_previews_version_conflict", ...input.family } };
  }
  if (!input.family.incomingPreviewsEnabled) {
    return { status: 409, body: { error: "incoming_previews_family_off", ...input.family } };
  }
  return null;
}
