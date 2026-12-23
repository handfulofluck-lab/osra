import { createHmac, timingSafeEqual } from "node:crypto";
import { z } from "zod";
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { checkActiveConsent } from "./consent.js";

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

/** The switch an upload's app name belongs to. */
export function previewAppKey(appName: string): string {
  const key = appName.trim().toLowerCase();
  return key === "x" ? "twitter" : key;
}

/** True only when both switches are on for this app. */
export function incomingPreviewAllowed(family: unknown, map: unknown, appName: string): boolean {
  if (!familyPreviewState(family).incomingPreviewsEnabled) return false;
  return (readPreviewMap(map) as Record<string, boolean | undefined>)[previewAppKey(appName)] === true;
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

/**
 * True once a Store build with the notification listener may exist. Set `OSRA_STORE_LISTENER_RELEASED=1` before the
 * first such build is given to anyone. Until then only Full can send a notification or SMS item, so one from a phone
 * with no stored edition proves it runs Full. Afterwards it proves nothing: the mark is never set again, and a phone
 * with neither an edition nor the mark is refused.
 */
export function storeListenerReleased(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.OSRA_STORE_LISTENER_RELEASED === "1";
}

/** Whether this item marks its phone as running Full. */
export function provesLegacyFull(input: {
  source: string | undefined;
  storedFlavour: string | null | undefined;
  requestFlavour: string | null | undefined;
}): boolean {
  return !storeListenerReleased() && (input.source === "notification" || input.source === "sms") &&
    (!input.storedFlavour || input.storedFlavour === "full") && input.requestFlavour !== "play";
}

/** The reason for a notification item from a phone whose edition is unknown after the Store listener shipped. */
export const EDITION_UNCONFIRMED = "edition_unconfirmed";

export function editionUnconfirmed(source: string | undefined, device: { clientFlavour?: string | null; legacyFullSeenAt?: Date | null }): boolean {
  return storeListenerReleased() && source === "notification" && !device.clientFlavour && !device.legacyFullSeenAt;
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

/** How often each app's switch changed. Anything that is not a count reads as zero. */
export type PreviewRevisions = Partial<Record<IncomingPreviewApp, number>>;

export function readPreviewRevisions(raw: unknown): PreviewRevisions {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return {};
  const out: PreviewRevisions = {};
  for (const app of INCOMING_PREVIEW_APPS) {
    if (!Object.hasOwn(raw, app)) continue;
    const value = (raw as Record<string, unknown>)[app];
    if (typeof value === "number" && Number.isSafeInteger(value) && value > 0) out[app] = value;
  }
  return out;
}

/** The revisions after a save: one higher for every app whose switch changes, in either direction. */
export function nextPreviewRevisions(
  revisions: PreviewRevisions,
  stored: IncomingPreviewMap,
  next: IncomingPreviewMap,
): PreviewRevisions {
  const out = { ...revisions };
  for (const app of INCOMING_PREVIEW_APPS) {
    if ((stored[app] ?? false) !== (next[app] ?? false)) out[app] = (out[app] ?? 0) + 1;
  }
  return out;
}

/** The reason for a preview read under a permission that is no longer the current one. Permanent, like the "off" one. */
export const PREVIEW_NOT_CURRENT = "preview_not_current";

/** `SocialEvent.origin` of a flagged Play preview. */
export const PLAY_PREVIEW_ORIGIN = "play_preview";

function previewKey(env: NodeJS.ProcessEnv = process.env): Buffer {
  const secret = env.VAULT_KEY || env.INTERNAL_HMAC_SECRET;
  if (secret) return createHmac("sha256", secret).update("osra:preview-permission:v1").digest();
  if (env.NODE_ENV === "production") throw new Error("VAULT_KEY or INTERNAL_HMAC_SECRET is required in production");
  return Buffer.from("dev-preview-permission-key", "utf8");
}

const keyed = (parts: Array<string | number>) =>
  createHmac("sha256", previewKey()).update(JSON.stringify(parts)).digest("base64url");

/** Everything the permission depends on, read from the server's own records. */
export interface PreviewPermissionState {
  family: FamilyPreviewState;
  map: IncomingPreviewMap;
  revisions: PreviewRevisions;
  /** A new row starts its revisions again, so its id is part of the token. */
  ruleSetId: string;
  consentId: string | null;
  consentReason: string | null;
}

export async function loadPreviewPermission(
  childId: string,
  db: Pick<Prisma.TransactionClient, "child" | "consentRecord"> = prisma,
): Promise<PreviewPermissionState> {
  const child = await db.child.findUnique({
    where: { id: childId },
    select: {
      family: { select: { ...FAMILY_PREVIEW_SELECT, region: true } },
      ruleSet: { select: { id: true, incomingPreviews: true, incomingPreviewRevisions: true } },
    },
  });
  const consent = await checkActiveConsent(childId, child?.family?.region, db);
  return {
    family: familyPreviewState(child?.family),
    map: readPreviewMap(child?.ruleSet?.incomingPreviews),
    revisions: readPreviewRevisions(child?.ruleSet?.incomingPreviewRevisions),
    ruleSetId: child?.ruleSet?.id ?? "",
    consentId: consent.active ? consent.consent?.id ?? null : null,
    consentReason: consent.active ? null : consent.reason ?? "parental_consent_required",
  };
}

/**
 * The current permission for one phone and app, or null when previews are not allowed. The phone compares it for
 * equality only. It differs after every accepted change of consent, the family switch or this app's switch, also
 * when everything ends on again, because each of the three leaves a new id or a higher number behind.
 */
export function previewToken(state: PreviewPermissionState, deviceId: string, childId: string, app: string): string | null {
  if (!state.consentId || !incomingPreviewAllowed(state.family, state.map, app)) return null;
  const key = previewAppKey(app);
  return keyed([
    "token", deviceId, childId, key, state.consentId, state.family.incomingPreviewsVersion,
    state.ruleSetId, state.revisions[key as IncomingPreviewApp] ?? 0,
  ]);
}

/** Every app that is allowed now, with its token. An app that is not allowed is absent. */
export function previewTokens(state: PreviewPermissionState, deviceId: string, childId: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const app of INCOMING_PREVIEW_APPS) {
    const token = previewToken(state, deviceId, childId, app);
    if (token) out[app] = token;
  }
  return out;
}

/** Changes with the pairing and with every new consent, not with a switch. A new value means: show the disclosure again. */
export function previewDisclosureId(state: PreviewPermissionState, deviceId: string, childId: string): string | null {
  return state.consentId ? keyed(["disclosure", deviceId, childId, state.consentId]) : null;
}

/** Why a Play preview is refused right now, or null when it is allowed. */
export function previewUploadRefusal(
  state: PreviewPermissionState,
  input: { deviceId: string | undefined; childId: string; app: string; token: string | undefined },
): string | null {
  if (state.consentReason) return state.consentReason;
  if (!incomingPreviewAllowed(state.family, state.map, input.app)) return INCOMING_PREVIEWS_OFF;
  const current = input.deviceId ? previewToken(state, input.deviceId, input.childId, input.app) : null;
  if (!current || !input.token) return PREVIEW_NOT_CURRENT;
  const [a, b] = [Buffer.from(current), Buffer.from(input.token)];
  return a.length === b.length && timingSafeEqual(a, b) ? null : PREVIEW_NOT_CURRENT;
}
