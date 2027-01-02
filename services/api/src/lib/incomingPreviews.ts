import { createHmac, timingSafeEqual } from "node:crypto";
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { checkActiveConsent } from "./consent.js";
import { loadConsentPeriod } from "./consentPeriod.js";
import { DEFAULT_RULESET } from "./defaultRules.js";
import { chatCheckAvailability, resolveMarket, type MarketSignals } from "./marketGate.js";
import { normalizeSocialMonitoring } from "./socialMonitoringMap.js";

/**
 * ADR-0090 (#1981): checks of incoming message previews on phones with OSRA Kids from Google Play. They have no
 * switch of their own. A preview is accepted when all of this is true:
 *
 * 1. previews are released on this server ([incomingPreviewsReleased]);
 * 2. the family is known to be outside the United States;
 * 3. consent is active;
 * 4. "Agree and continue" was tapped on this phone in this pairing, under the consent in force;
 * 5. Android's notification access is on;
 * 6. "Social monitoring" is on for the app.
 *
 * Anything missing, malformed or unknown is off, with one exception: an app without a stored "Social monitoring" value
 * is on, because the Parent app shows it as on and the phone reads it as on.
 */

/** The apps whose previews may be read. Same keys as `MonitoredApps.APP_KEYS` on Android. */
export const INCOMING_PREVIEW_APPS = [
  "whatsapp", "instagram", "tiktok", "snapchat", "twitter", "discord", "roblox",
  "line", "youtube", "telegram", "reddit", "messenger", "facebook", "facebook_lite",
] as const;
export type IncomingPreviewApp = (typeof INCOMING_PREVIEW_APPS)[number];

/** The reason a refused preview upload carries. It is permanent: the phone deletes the row and never retries it. */
export const INCOMING_PREVIEWS_OFF = "incoming_previews_off";

/**
 * Off unless `INCOMING_PREVIEWS_ENABLED=true`, for the whole server. It stays off for families until the lawyer has
 * signed the new wording and it is online (Karim, 25 Dec 2026).
 */
export function incomingPreviewsReleased(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.INCOMING_PREVIEWS_ENABLED === "true";
}

/**
 * Whether previews may be read in this family's country. The United States is out, and so is a family whose country is
 * not known. Unlike the other market gates this one also holds on the test server, so it can be tested there.
 */
export function previewMarketOpen(signals: MarketSignals | null | undefined): boolean {
  if (!signals) return false;
  const market = resolveMarket(signals);
  return market !== null && market !== "US" && chatCheckAvailability(signals).available;
}

/** The switch an upload's app name belongs to. */
export function previewAppKey(appName: string): string {
  const key = appName.trim().toLowerCase();
  return key === "x" ? "twitter" : key;
}

/**
 * The apps whose "Social monitoring" is on, as the parent sees it: a chat app without a stored choice shows as on in
 * the Parent app and is on for the phone. A child without a rules row has the defaults. A damaged map is off.
 */
export function previewAppsOn(ruleSet: { socialMonitoring?: unknown } | null | undefined): Set<IncomingPreviewApp> {
  const raw = ruleSet ? ruleSet.socialMonitoring : DEFAULT_RULESET.socialMonitoring;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return new Set();
  const map: Record<string, unknown> = normalizeSocialMonitoring(raw);
  return new Set(INCOMING_PREVIEW_APPS.filter((app) => !Object.hasOwn(map, app) || map[app] === true));
}

/**
 * Whether the preview rules decide this upload.
 *
 * OSRA Kids Full checks notifications under its own rules, and those must not change. The edition is the one stored
 * on the device record. The request's own client line may only add the check, never remove it: a phone stored as
 * Full or with no edition that calls itself `play` is held to them, and a phone stored as `play` stays held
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

/** How often each app's "Social monitoring" switch changed. Anything that is not a count reads as zero. */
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

/** The revisions a rules save stores: one higher for every app whose switch changes, in either direction. */
export function nextPreviewRevisions(
  stored: { socialMonitoring?: unknown; incomingPreviewRevisions?: unknown } | null | undefined,
  nextSocialMonitoring: unknown,
): PreviewRevisions {
  const out = readPreviewRevisions(stored?.incomingPreviewRevisions);
  const [before, after] = [previewAppsOn(stored), previewAppsOn({ socialMonitoring: nextSocialMonitoring })];
  for (const app of INCOMING_PREVIEW_APPS) {
    if (before.has(app) !== after.has(app)) out[app] = (out[app] ?? 0) + 1;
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

/** What the server stored about previews on one phone. */
export interface PreviewPhone {
  id: string;
  previewDisclosureId: string | null;
  previewAccess: boolean | null;
  previewRevision: number;
  previewReportedAt: Date | null;
}

/** Everything the permission of a child depends on, read from the server's own records. */
export interface PreviewPermissionState {
  childId: string;
  released: boolean;
  marketOpen: boolean;
  apps: ReadonlySet<IncomingPreviewApp>;
  revisions: PreviewRevisions;
  /** A new row starts its revisions again, so its id is part of the token. */
  ruleSetId: string;
  consentId: string | null;
  consentReason: string | null;
  /** The family's settings period, the same reference every other upload is checked against. Null: none runs. */
  period: string | null;
  /** The child's phones. A phone that isn't here has no permission. */
  phones: ReadonlyMap<string, PreviewPhone>;
}

export async function loadPreviewPermission(
  childId: string,
  db: Pick<Prisma.TransactionClient, "child" | "consentRecord"> = prisma,
): Promise<PreviewPermissionState> {
  const child = await db.child.findUnique({
    where: { id: childId },
    select: {
      family: { select: { region: true, timezone: true, timezoneSource: true } },
      ruleSet: { select: { id: true, socialMonitoring: true, incomingPreviewRevisions: true } },
      devices: {
        select: { id: true, previewDisclosureId: true, previewAccess: true, previewRevision: true, previewReportedAt: true },
      },
    },
  });
  const consent = await checkActiveConsent(childId, child?.family?.region, db);
  const period = consent.active ? await loadConsentPeriod(childId, db) : null;
  return {
    childId,
    released: incomingPreviewsReleased(),
    marketOpen: previewMarketOpen(child?.family),
    apps: child ? previewAppsOn(child.ruleSet) : new Set(),
    revisions: readPreviewRevisions(child?.ruleSet?.incomingPreviewRevisions),
    ruleSetId: child?.ruleSet?.id ?? "",
    consentId: consent.active ? consent.consent?.id ?? null : null,
    consentReason: consent.active ? null : consent.reason ?? "parental_consent_required",
    period: period?.reference ?? null,
    phones: new Map((child?.devices ?? []).map((phone) => [phone.id, phone])),
  };
}

/**
 * The notice this phone must have passed, or null while previews are not offered to it. It changes with the pairing and
 * with every new consent, not with a switch. A phone shows the notice as a step of its setup only while it has this id.
 */
export function previewDisclosureId(state: PreviewPermissionState, deviceId: string): string | null {
  if (!state.released || !state.marketOpen || !state.consentId || !state.phones.has(deviceId)) return null;
  return keyed(["disclosure", deviceId, state.childId, state.consentId]);
}

/** True when the current notice was passed on this phone and Android's notification access is on. */
function phoneReady(state: PreviewPermissionState, deviceId: string): boolean {
  const current = previewDisclosureId(state, deviceId);
  const phone = state.phones.get(deviceId);
  return current !== null && phone?.previewDisclosureId === current && phone.previewAccess === true;
}

/**
 * The current permission for one phone and app, or null when previews are not allowed. The phone compares it for
 * equality only. It differs after every accepted change of consent, the app's switch, the notice or the access, also
 * when everything ends on again, because each of them leaves a new id or a higher number behind. It also differs when
 * protection starts again with the consent unchanged: the settings period is part of it.
 */
export function previewToken(state: PreviewPermissionState, deviceId: string, app: string): string | null {
  const key = previewAppKey(app) as IncomingPreviewApp;
  if (!state.period || !state.apps.has(key) || !phoneReady(state, deviceId)) return null;
  return keyed([
    "token", deviceId, state.childId, key, state.consentId ?? "", state.ruleSetId, state.revisions[key] ?? 0,
    state.phones.get(deviceId)?.previewRevision ?? 0, state.period,
  ]);
}

/** Every app that is allowed now, with its token. An app that is not allowed is absent. */
export function previewTokens(state: PreviewPermissionState, deviceId: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const app of INCOMING_PREVIEW_APPS) {
    const token = previewToken(state, deviceId, app);
    if (token) out[app] = token;
  }
  return out;
}

/** Why a Play preview is refused right now, or null when it is allowed. */
export function previewUploadRefusal(
  state: PreviewPermissionState,
  input: { deviceId: string | undefined; app: string; token: string | undefined },
): string | null {
  if (state.consentReason) return state.consentReason;
  const key = previewAppKey(input.app) as IncomingPreviewApp;
  if (!state.released || !state.marketOpen || !state.apps.has(key)) return INCOMING_PREVIEWS_OFF;
  const current = input.deviceId ? previewToken(state, input.deviceId, input.app) : null;
  if (!current || !input.token) return PREVIEW_NOT_CURRENT;
  const [a, b] = [Buffer.from(current), Buffer.from(input.token)];
  return a.length === b.length && timingSafeEqual(a, b) ? null : PREVIEW_NOT_CURRENT;
}

/** An unchanged report is written again only after this long: the phone asks at every message. */
const REPORT_REFRESH_MS = 10 * 60_000;

/**
 * Stores what a phone says: the notice passed on it, and whether notification access is on. Only the current notice
 * counts; any other id, and none, is stored as "not passed". Nothing is stored while previews are not offered to the
 * phone. Returns the state to answer from.
 */
export async function recordPreviewReport(
  childId: string,
  deviceId: string,
  report: { passedDisclosureId: string | null; notificationAccess: boolean },
  now: Date = new Date(),
): Promise<PreviewPermissionState> {
  for (let attempt = 0; ; attempt += 1) {
    const state = await loadPreviewPermission(childId);
    const phone = state.phones.get(deviceId);
    if (!phone) return state;
    const current = previewDisclosureId(state, deviceId);
    if (current === null) return state;
    const passed = report.passedDisclosureId === current ? current : null;
    const changed = phone.previewDisclosureId !== passed || phone.previewAccess !== report.notificationAccess;
    const fresh = phone.previewReportedAt !== null && now.getTime() - phone.previewReportedAt.getTime() < REPORT_REFRESH_MS;
    if (!changed && fresh) return state;
    // Compared with the revision that was read, so two reports at once cannot leave a change without a new number.
    const written = await prisma.device.updateMany({
      where: { id: deviceId, previewRevision: phone.previewRevision },
      data: {
        previewDisclosureId: passed,
        previewAccess: report.notificationAccess,
        previewReportedAt: now,
        ...(changed ? { previewRevision: { increment: 1 } } : {}),
      },
    });
    if (written.count > 0) return loadPreviewPermission(childId);
    if (attempt === 2) throw new Error("preview report kept changing");
  }
}

/** How old a phone's word may be and still count as "running". A sleeping phone can be silent for hours. */
export const PREVIEW_REPORT_MAX_AGE_MS = 24 * 60 * 60_000;

/** What the Parent app says about one phone. It never says "running" on a guess. */
export type MessagePreviewStatus =
  | "running"
  /** The notice was not passed in this pairing, or consent was given again since. */
  | "needs_notice"
  /** The notice was passed, and Android's notification access is off. */
  | "needs_access"
  /** The phone has never said, as an older OSRA Kids, or not for a day. */
  | "not_confirmed"
  /** Previews are not offered in this family's country, or the country is not known. */
  | "not_available";

/** Null: nothing to say, because previews are not released, protection is off, or every chat app is switched off. */
export function messagePreviewStatus(state: PreviewPermissionState, deviceId: string, now: Date): MessagePreviewStatus | null {
  if (!state.released || state.consentReason || state.apps.size === 0) return null;
  if (!state.marketOpen) return "not_available";
  const phone = state.phones.get(deviceId);
  if (!phone?.previewReportedAt) return "not_confirmed";
  if (phone.previewDisclosureId !== previewDisclosureId(state, deviceId)) return "needs_notice";
  if (phone.previewAccess !== true) return "needs_access";
  return now.getTime() - phone.previewReportedAt.getTime() > PREVIEW_REPORT_MAX_AGE_MS ? "not_confirmed" : "running";
}

type StatusDevice = { id: string; childId: string; platform: string; clientFlavour?: string | null };

/** The status of every phone with OSRA Kids from Google Play. A device that isn't in the map gets no line. */
export async function messagePreviewStatuses(
  devices: readonly StatusDevice[],
  now: Date = new Date(),
): Promise<Map<string, MessagePreviewStatus>> {
  const out = new Map<string, MessagePreviewStatus>();
  // OSRA Kids Full reads notifications under its own rules, and an iPhone has none to read.
  const phones = incomingPreviewsReleased()
    ? devices.filter((d) => d.platform === "android" && d.clientFlavour === "play")
    : [];
  await Promise.all([...new Set(phones.map((d) => d.childId))].map(async (childId) => {
    const state = await loadPreviewPermission(childId);
    for (const phone of phones.filter((d) => d.childId === childId)) {
      const status = messagePreviewStatus(state, phone.id, now);
      if (status) out.set(phone.id, status);
    }
  }));
  return out;
}
