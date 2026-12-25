import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { ageBounds } from "./childAge.js";
import { isValidTimeZone } from "./digestSchedule.js";
import { PLACEHOLDER_US_CONSENT_TEXT, SIGNED_US_CONSENT_TEXT, type UsConsentText } from "./usConsentText.js";

/**
 * #1372: which restricted features are released, and for whom (final legal pack of 29 Nov 2026).
 *
 * Everything here is a reviewed constant. There is deliberately no environment variable, database column,
 * request field or support route that can turn one on: Terms section 4 says no such feature may be activated
 * "through a support request, manual backend change, test account, older app version or unofficial download".
 * Turning one on is a reviewed change to this file, and `test/market-gate.test.ts` fails until it is changed
 * with it.
 */
export const LEGAL_FLAGS = Object.freeze({
  /** Schedule 2: OFF until the signed C22 opinion and a written activation notice. */
  chat_check_us: false,
  /** Schedule 11: OFF until each region's own release. */
  ai_model_learning_us: false,
  ai_model_learning_other_regions: false,
  // The four below have no code path in this API. The test asserts that nothing reads them.
  third_party_ai_processing: false,
  external_labeling: false,
  behavioral_advertising_child_app: false,
  sale_or_third_party_marketing_data: false,
} as const satisfies Record<string, boolean>);

export type Market = "US" | "EU" | "UK" | "PK" | "OTHER";

/**
 * D5: the markets where Chat Check is released. Empty until Karim signs the list. US needs
 * `LEGAL_FLAGS.chat_check_us` as well, so adding it here alone does nothing.
 */
export const CHAT_CHECK_RELEASED_MARKETS: readonly Market[] = Object.freeze([]);

/** D2: no US under-13 pairing in production until the consent step (#1477) is approved. It also needs the signed text. */
export const US_UNDER_13_PAIRING_RELEASED: boolean = false;

/** Protection ends on this birthday (Terms section 3). */
export const ADULT_AGE = 18;
/** The US under-13 block ends on this birthday. */
export const US_CONSENT_AGE = 13;

/**
 * Whether the gates apply. They do in every `NODE_ENV=production` stack except staging and load test, which
 * hold synthetic families only. `scripts/check-production-taskdef.mjs` requires `NODE_ENV=production` and
 * refuses `OSRA_DEPLOYMENT_SCOPE` on a production task, so a production stack cannot opt out.
 */
export function releaseGatesEnforced(env: NodeJS.ProcessEnv = process.env): boolean {
  if (env.NODE_ENV !== "production") return false;
  return env.OSRA_DEPLOYMENT_SCOPE !== "staging" && env.OSRA_DEPLOYMENT_SCOPE !== "loadtest";
}

const US_ZONES = new Set([
  ..."Adak Anchorage Boise Chicago Denver Detroit Fort_Wayne Indianapolis Juneau Knox_IN Los_Angeles Louisville Menominee Metlakatla New_York Nome Phoenix Puerto_Rico Shiprock Sitka St_Thomas Virgin Yakutat"
    .split(" ").map((city) => `America/${city}`),
  "Pacific/Honolulu", "Pacific/Johnston", "Pacific/Guam", "Pacific/Saipan", "Pacific/Pago_Pago", "Pacific/Samoa", "Pacific/Midway",
  "Navajo", "EST5EDT", "CST6CDT", "MST7MDT", "PST8PDT", "EST", "MST", "HST",
]);
const US_ZONE_PREFIXES = ["US/", "America/Indiana/", "America/Kentucky/", "America/North_Dakota/"];
const UK_ZONES = new Set(["Europe/London", "Europe/Belfast", "GB", "GB-Eire"]);
const PK_ZONES = new Set(["Asia/Karachi"]);
/** EU and EEA: the family region "EU" covers both. */
const EU_ZONES = new Set([
  ..."Amsterdam Athens Berlin Bratislava Brussels Bucharest Budapest Busingen Copenhagen Dublin Helsinki Lisbon Ljubljana Luxembourg Madrid Malta Mariehamn Nicosia Oslo Paris Prague Riga Rome Sofia Stockholm Tallinn Vaduz Vienna Vilnius Warsaw Zagreb"
    .split(" ").map((city) => `Europe/${city}`),
  "Asia/Nicosia", "Asia/Famagusta", "Atlantic/Reykjavik", "Atlantic/Canary", "Atlantic/Madeira", "Atlantic/Azores", "Africa/Ceuta",
  "Arctic/Longyearbyen", "Eire", "Iceland", "Poland", "Portugal",
]);

/** The market an IANA zone lies in, or null when the zone says nothing about a place (UTC, Etc/…, invalid). */
export function marketOfTimeZone(timeZone: string | null | undefined): Market | null {
  if (!timeZone || !isValidTimeZone(timeZone)) return null;
  if (US_ZONES.has(timeZone) || US_ZONE_PREFIXES.some((prefix) => timeZone.startsWith(prefix))) return "US";
  if (UK_ZONES.has(timeZone)) return "UK";
  if (PK_ZONES.has(timeZone)) return "PK";
  if (EU_ZONES.has(timeZone)) return "EU";
  return /^(Africa|America|Antarctica|Asia|Atlantic|Australia|Europe|Indian|Pacific)\//.test(timeZone) ? "OTHER" : null;
}

export interface MarketSignals {
  region: string | null | undefined;
  timezone: string | null | undefined;
  timezoneSource: string | null | undefined;
}

/** The time zone counts only when a device or a parent set it; the column's default says nothing. */
function zoneMarket(signals: MarketSignals): Market | null {
  if (signals.timezoneSource !== "device" && signals.timezoneSource !== "parent") return null;
  return marketOfTimeZone(signals.timezone);
}

/**
 * The family's market, or null when it is unknown or the signals disagree (a null keeps restricted features
 * off). `region` is US/EU/UK/OTHER, so Pakistan is only visible through the time zone; a family without a
 * usable zone is therefore unknown, whatever its region says.
 */
export function resolveMarket(signals: MarketSignals): Market | null {
  const zone = zoneMarket(signals);
  if (zone === null) return null;
  const region = signals.region?.trim().toUpperCase();
  if (region === "OTHER") return zone === "PK" || zone === "OTHER" ? zone : null;
  return region === zone ? zone : null;
}

export type ChatCheckAvailability =
  | { available: true }
  | { available: false; reason: "market_unknown" | "market_not_released" };

export function chatCheckAvailability(
  signals: MarketSignals,
  env: NodeJS.ProcessEnv = process.env,
  released: readonly Market[] = CHAT_CHECK_RELEASED_MARKETS,
): ChatCheckAvailability {
  if (!releaseGatesEnforced(env)) return { available: true };
  const market = resolveMarket(signals);
  if (market === null) return { available: false, reason: "market_unknown" };
  if (market === "US" && !LEGAL_FLAGS.chat_check_us) return { available: false, reason: "market_not_released" };
  return released.includes(market) ? { available: true } : { available: false, reason: "market_not_released" };
}

/** AI learning from family content, per region. Consent is a separate check and never replaces this one. */
export function aiModelLearningReleased(
  regions: readonly (string | null | undefined)[],
  env: NodeJS.ProcessEnv = process.env,
): boolean {
  if (!releaseGatesEnforced(env)) return true;
  const us = regions.some((region) => region?.trim().toUpperCase() === "US");
  return us ? LEGAL_FLAGS.ai_model_learning_us : LEGAL_FLAGS.ai_model_learning_other_regions;
}

/**
 * #1477: whether a parent can consent for a US child under 13. In production only the reviewed constant and the signed
 * text decide. Elsewhere `US_CHILD_CONSENT_ENABLED=1` opens the step for testing, with a placeholder text.
 */
export function usConsentStepOn(env: NodeJS.ProcessEnv = process.env): boolean {
  if (releaseGatesEnforced(env)) return US_UNDER_13_PAIRING_RELEASED && SIGNED_US_CONSENT_TEXT !== null;
  return env.US_CHILD_CONSENT_ENABLED === "1";
}

/** The text to show, or null when the step is off. */
export function usConsentText(env: NodeJS.ProcessEnv = process.env): UsConsentText | null {
  if (!usConsentStepOn(env)) return null;
  return SIGNED_US_CONSENT_TEXT ?? (releaseGatesEnforced(env) ? null : PLACEHOLDER_US_CONSENT_TEXT);
}

/** `ConsentRecord.method` of the consent that opens a US child under 13. Only the server stores it; no app can send it. */
export const US_CONSENT_METHOD = "store_payment_notice";

export type StoredConsent = { method: string; revokedAt: Date | null; expiresAt: Date | null };
export const STORED_CONSENT_SELECT = { method: true, revokedAt: true, expiresAt: true } as const;

/** Whether the parent's consent by notice and payment stands. A caller that did not load the records gets no. */
export function hasUsConsent(consents: readonly StoredConsent[] | undefined, now: Date = new Date()): boolean {
  return (consents ?? []).some((c) => c.method === US_CONSENT_METHOD && !c.revokedAt && (!c.expiresAt || c.expiresAt > now));
}

/** Neutral codes: neither says why, because the answer also reaches the child's phone. */
export type ChildGateReason = "not_yet_available" | "monitoring_ended";

/** The family's zone, or null while only the column's default is there. */
export function familyZone(signals: Pick<MarketSignals, "timezone" | "timezoneSource">): string | null {
  const set = signals.timezoneSource === "device" || signals.timezoneSource === "parent";
  return set ? signals.timezone ?? null : null;
}

/** Whether this may be a US child under 13: any signal that says US counts, and the later birthday when the day is unsure. */
export function isUsUnder13(birthDate: Date | null | undefined, signals: MarketSignals, now: Date = new Date()): boolean {
  const mayBeUs = signals.region?.trim().toUpperCase() === "US" || zoneMarket(signals) === "US";
  const age = ageBounds(birthDate, familyZone(signals), now);
  return mayBeUs && age !== null && age.youngest < US_CONSENT_AGE;
}

/**
 * Whether OSRA may process this child's data at all.
 * - A child without a date of birth is closed: the date is never guessed.
 * - A child is closed from the start of their 18th birthday (Terms section 3).
 * - A child under 13 is closed when any signal says US (Schedule 3, D2), unless the consent step is on and the parent
 *   completed it. The signals need not agree: a US time zone on an "OTHER" family is enough.
 * The day is the one in the family's time zone. A family without a set zone gets the safe side of both rules.
 */
export function childGate(
  birthDate: Date | null | undefined,
  signals: MarketSignals,
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
  usConsented = false,
): ChildGateReason | null {
  const enforced = releaseGatesEnforced(env);
  const stepOn = usConsentStepOn(env);
  if (enforced) {
    const age = ageBounds(birthDate, familyZone(signals), now);
    if (age === null) return "not_yet_available";
    if (age.oldest >= ADULT_AGE) return "monitoring_ended";
  }
  // Where the gates don't apply, switching the step on brings this one with it, or there would be nothing to test.
  if ((enforced || stepOn) && !(stepOn && usConsented) && isUsUnder13(birthDate, signals, now)) return "not_yet_available";
  return null;
}

type GatedChild = { birthDate: Date | null; consents?: readonly StoredConsent[] };

/** [childGate] with the consent records of a child already read. */
export function childGateWith(
  child: GatedChild,
  signals: MarketSignals,
  now: Date = new Date(),
): ChildGateReason | null {
  return childGate(child.birthDate, signals, now, process.env, hasUsConsent(child.consents, now));
}

/** Whether the family's zone alone closes this child: without it the child would be open. */
export function closedByTimeZone(child: GatedChild, family: MarketSignals): boolean {
  return childGateWith(child, family) !== null
    && childGateWith(child, { region: family.region, timezone: null, timezoneSource: "default" }) === null;
}

const US_CONSENTS = { where: { method: US_CONSENT_METHOD, revokedAt: null }, select: STORED_CONSENT_SELECT } as const;

/** [childGate] for a stored child. A child or family that cannot be read is closed. */
export async function childGateFor(
  childId: string,
  db: Pick<Prisma.TransactionClient, "child"> = prisma,
  now: Date = new Date(),
): Promise<ChildGateReason | null> {
  if (!releaseGatesEnforced() && !usConsentStepOn()) return null;
  const child = await db.child.findUnique({
    where: { id: childId },
    select: {
      birthDate: true,
      family: { select: { region: true, timezone: true, timezoneSource: true } },
      consents: US_CONSENTS,
    },
  });
  if (!child?.family) return "not_yet_available";
  return childGateWith(child, child.family, now);
}

/**
 * How protection ended for a child the age gate closes, or null when that is no real end: a child without a date of
 * birth, or one who was never open. `lib/consent.ts` explains the kinds.
 */
export async function gateEndKind(childId: string, reason: ChildGateReason): Promise<"final" | "pause" | null> {
  const child = await prisma.child.findUnique({
    where: { id: childId },
    select: { birthDate: true, protectionEndConfirmedAt: true, family: { select: { region: true, timezone: true, timezoneSource: true } }, consents: US_CONSENTS },
  });
  if (!child?.family) return null;
  if (child.protectionEndConfirmedAt) return "final";
  if (child.family.timezoneSource === "device" && closedByTimeZone(child, child.family)) return "pause";
  return reason === "monitoring_ended" ? "final" : null;
}

/**
 * The moment a 13th birthday opened this child, or null when no birthday did: outside the US rule, or still closed.
 * Nobody writes that moment down, so it is worked out from the date: closed a day and a half before the day begins
 * in UTC, open by the end of it everywhere. Exact to the minute, and the same at every call.
 *
 * A child whose parent had consented (#1477) was open already, so the birthday started nothing. `consents` includes
 * the withdrawn ones: a consent withdrawn after the birthday still stood on that day.
 */
export function openedByBirthday(
  birthDate: Date | null | undefined,
  signals: MarketSignals,
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
  consents: readonly StoredConsent[] = [],
): Date | null {
  if (!birthDate || childGate(birthDate, signals, now, env) !== null) return null;
  const birthday = Date.UTC(birthDate.getUTCFullYear() + US_CONSENT_AGE, birthDate.getUTCMonth(), birthDate.getUTCDate());
  const openAt = (minute: number) => childGate(birthDate, signals, new Date(from + minute * 60_000), env) === null;
  const from = birthday - 36 * 3_600_000;
  let [closed, open] = [0, 72 * 60];
  if (openAt(closed)) return null;
  while (open - closed > 1) {
    const middle = Math.floor((open + closed) / 2);
    if (openAt(middle)) open = middle;
    else closed = middle;
  }
  const opened = new Date(from + open * 60_000);
  const stood = consents.some((c) => c.method === US_CONSENT_METHOD &&
    (!c.revokedAt || c.revokedAt > opened) && (!c.expiresAt || c.expiresAt > opened));
  return stood ? null : opened;
}

/** When protection last started again for a child, by a parent's act or by a birthday; null when it never stopped. */
export function lastNewStart(
  child: GatedChild & { protectionRestartedAt: Date | null; family: MarketSignals | null },
  now: Date = new Date(),
): Date | null {
  const birthday = child.family ? openedByBirthday(child.birthDate, child.family, now, process.env, child.consents) : null;
  const stored = child.protectionRestartedAt;
  return birthday && (!stored || birthday > stored) ? birthday : stored;
}

/** [lastNewStart] for a stored child. */
export async function lastNewStartFor(
  childId: string,
  db: Pick<Prisma.TransactionClient, "child"> = prisma,
  now: Date = new Date(),
): Promise<Date | null> {
  const child = await db.child.findUnique({
    where: { id: childId },
    select: { birthDate: true, protectionRestartedAt: true, family: { select: { region: true, timezone: true, timezoneSource: true } }, consents: { where: { method: US_CONSENT_METHOD }, select: STORED_CONSENT_SELECT } },
  });
  return child ? lastNewStart(child, now) : null;
}

/** Longer than every silent time a device may have (six hours on an iPhone). */
const BIRTHDAY_GRACE_MS = 12 * 3_600_000;

/**
 * For each child: "closed", or when protection last started again. A child that isn't in the map never stopped.
 * A birthday can open a child too, and nobody writes that down: for the first hours it counts as starting now.
 */
export async function gateRunningSince(childIds: string[], now: Date): Promise<Map<string, Date | "closed">> {
  const result = new Map<string, Date | "closed">();
  const children = await prisma.child.findMany({
    where: { id: { in: childIds } },
    select: { id: true, birthDate: true, protectionRestartedAt: true, family: { select: { region: true, timezone: true, timezoneSource: true } }, consents: US_CONSENTS },
  });
  const known = new Map((children ?? []).map((c) => [c.id, c]));
  for (const id of childIds) {
    const child = known.get(id);
    if ((releaseGatesEnforced() || usConsentStepOn()) && (!child?.family || childGateWith(child, child.family, now) !== null)) result.set(id, "closed");
    else if (child?.family && childGateWith(child, child.family, new Date(now.getTime() - BIRTHDAY_GRACE_MS)) !== null) result.set(id, now);
    else if (child?.protectionRestartedAt) result.set(id, child.protectionRestartedAt);
  }
  return result;
}

/** Every rule key that lets a phone read chat text. Kept equal to the agent's `MonitoredApps.APP_KEYS` plus SMS. */
export const CHAT_CHECK_RULE_KEYS = Object.freeze([
  "whatsapp", "instagram", "tiktok", "snapchat", "twitter", "x", "discord", "roblox", "line", "youtube",
  "telegram", "reddit", "messenger", "facebook", "facebook_lite", "sms",
]);

/**
 * The switches a phone receives while Chat Check is closed: every chat key explicitly off, because the agent
 * reads a missing key as on. The parent's stored choices are not changed. `youtube` is one switch on the phone
 * for both on-screen text and YouTube searches, so both stop; web search keeps its own switch.
 */
export function closeChatCheckSwitches(socialMonitoring: unknown): Record<string, boolean> {
  const stored = socialMonitoring && typeof socialMonitoring === "object" && !Array.isArray(socialMonitoring)
    ? (socialMonitoring as Record<string, boolean>)
    : {};
  return { ...stored, ...Object.fromEntries(CHAT_CHECK_RULE_KEYS.map((key) => [key, false])) };
}
