import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { ageBounds } from "./childAge.js";
import { isValidTimeZone } from "./digestSchedule.js";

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
  /** Schedule 11: the box for AI learning may be shown, in the markets of [AI_LEARNING_MARKETS]. */
  ai_learning_box: false,
  /** Schedule 11: messages may be collected and exported for AI learning, in the same markets. A release of its own. */
  ai_learning_collection: false,
  /** Parents' "Concerning" and "Not concerning" may be counted, in the markets of [VOTE_COUNT_MARKETS]. Takes no message. */
  ai_vote_counts: false,
  // The four below have no code path in this API. The test asserts that nothing reads them.
  third_party_ai_processing: false,
  external_labeling: false,
  behavioral_advertising_child_app: false,
  sale_or_third_party_marketing_data: false,
} as const satisfies Record<string, boolean>);

export type Market = "US" | "EU" | "UK" | "PK" | "OTHER";

/**
 * D5: where Chat Check is released: everywhere except the US, Pakistan included. The EU and the UK are not in the list
 * yet and have a release of their own. An entry is a market of [Market], which opens every country in it, or one country as its two-letter ISO code ("AE"). "OTHER" is the whole rest of the world, so a
 * list of single countries names each of them. US needs `LEGAL_FLAGS.chat_check_us` as well, so adding it here alone
 * does nothing. The US, its territories and codes of former countries don't belong here; a test refuses them.
 */
export const CHAT_CHECK_RELEASED_MARKETS: readonly string[] = Object.freeze(["OTHER", "PK"]);

/** D2: no US under-13 pairing until a consent method meeting 16 C.F.R. §312.5 is approved and built. */
export const US_UNDER_13_PAIRING_RELEASED: boolean = false;

/** Protection ends on this birthday (Terms section 3). */
export const ADULT_AGE = 18;
/** The US under-13 block ends on this birthday. */
const US_CONSENT_AGE = 13;

/**
 * Whether the gates apply. They do in every `NODE_ENV=production` stack except staging and load test, which
 * hold synthetic families only. `scripts/check-production-taskdef.mjs` requires `NODE_ENV=production` and
 * refuses `OSRA_DEPLOYMENT_SCOPE` on a production task, so a production stack cannot opt out.
 */
export function releaseGatesEnforced(env: NodeJS.ProcessEnv = process.env): boolean {
  if (env.NODE_ENV !== "production") return false;
  return env.OSRA_DEPLOYMENT_SCOPE !== "staging" && env.OSRA_DEPLOYMENT_SCOPE !== "loadtest";
}

/** The US and its territories as ISO codes. None of them belongs on a release list; the US has its own switches. */
const US_PLACES: readonly string[] = ["US", "PR", "VI", "GU", "MP", "AS", "UM"];

/** A server also accepts a zone name in other capitals, so names are compared in small letters. */
const zoneNames = (names: string[]) => new Set(names.map((name) => name.toLowerCase()));

const US_ZONES = zoneNames([
  ..."Adak Atka Anchorage Boise Chicago Denver Detroit Fort_Wayne Indianapolis Juneau Knox_IN Los_Angeles Louisville Menominee Metlakatla New_York Nome Phoenix Puerto_Rico Shiprock Sitka St_Thomas Virgin Yakutat"
    .split(" ").map((city) => `America/${city}`),
  "Pacific/Honolulu", "Pacific/Johnston", "Pacific/Guam", "Pacific/Saipan", "Pacific/Pago_Pago", "Pacific/Samoa", "Pacific/Midway", "Pacific/Wake",
  "Navajo", "EST5EDT", "CST6CDT", "MST7MDT", "PST8PDT", "EST", "MST", "HST",
]);
const US_ZONE_PREFIXES = ["us/", "america/indiana/", "america/kentucky/", "america/north_dakota/"];
const UK_ZONES = zoneNames(["Europe/London", "Europe/Belfast", "GB", "GB-Eire"]);
const PK_ZONES = zoneNames(["Asia/Karachi"]);
/** EU and EEA: the family region "EU" covers both. With the French places overseas that belong to the EU. */
const EU_ZONES = zoneNames([
  ..."Amsterdam Athens Berlin Bratislava Brussels Bucharest Budapest Busingen Copenhagen Dublin Helsinki Lisbon Ljubljana Luxembourg Madrid Malta Mariehamn Nicosia Oslo Paris Prague Riga Rome Sofia Stockholm Tallinn Vaduz Vienna Vilnius Warsaw Zagreb"
    .split(" ").map((city) => `Europe/${city}`),
  "Asia/Nicosia", "Asia/Famagusta", "Atlantic/Reykjavik", "Atlantic/Canary", "Atlantic/Madeira", "Atlantic/Azores", "Africa/Ceuta",
  "America/Cayenne", "America/Guadeloupe", "America/Marigot", "America/Martinique", "Indian/Mayotte", "Indian/Reunion",
  "Arctic/Longyearbyen", "Eire", "Iceland", "Poland", "Portugal",
]);

const oneNames = new Map<string, string>();

/** One name for all names of a valid zone. Kept, because the runtime is slow to answer and every rules answer asks. */
function oneZoneName(zone: string): string {
  const key = zone.toLowerCase();
  let name = oneNames.get(key);
  if (!name) oneNames.set(key, name = new Intl.DateTimeFormat("en", { timeZone: zone }).resolvedOptions().timeZone);
  return name;
}

const zonesByCountry = new Map<string, ReadonlySet<string>>();

function zonesOf(country: string): ReadonlySet<string> {
  let zones = zonesByCountry.get(country);
  if (!zones) {
    const place = new Intl.Locale(`und-${country}`) as Intl.Locale & { timeZones?: string[]; getTimeZones?: () => string[] };
    // A code of a former country turns into its successor's (SU into RU). It names no country of today.
    const found = place.region === country ? place.getTimeZones?.() ?? place.timeZones ?? [] : [];
    zones = new Set(found.map(oneZoneName));
    zonesByCountry.set(country, zones);
  }
  return zones;
}

/** The market an IANA zone lies in, or null when the zone says nothing about a place (UTC, Etc/…, invalid). */
export function marketOfTimeZone(timeZone: string | null | undefined): Market | null {
  if (!timeZone || !isValidTimeZone(timeZone)) return null;
  const name = timeZone.toLowerCase();
  if (US_ZONES.has(name) || US_ZONE_PREFIXES.some((prefix) => name.startsWith(prefix))) return "US";
  // The server's own table as well, for a US name the list above doesn't have.
  if (US_PLACES.some((place) => zonesOf(place).has(oneZoneName(timeZone)))) return "US";
  if (UK_ZONES.has(name)) return "UK";
  if (PK_ZONES.has(name)) return "PK";
  if (EU_ZONES.has(name)) return "EU";
  return /^(Africa|America|Antarctica|Asia|Atlantic|Australia|Europe|Indian|Pacific)\//i.test(timeZone) ? "OTHER" : null;
}

/**
 * Whether an IANA zone lies in this country (two-letter ISO code). Both sides get one name for a zone, so an older
 * name counts too. A code or zone the server's own table does not know is a no.
 */
export function timeZoneIsIn(country: string, timeZone: string | null | undefined): boolean {
  if (!timeZone || !/^[A-Z]{2}$/.test(country) || !isValidTimeZone(timeZone)) return false;
  return zonesOf(country).has(oneZoneName(timeZone));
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
  released: readonly string[] = CHAT_CHECK_RELEASED_MARKETS,
): ChatCheckAvailability {
  if (!releaseGatesEnforced(env)) return { available: true };
  const market = resolveMarket(signals);
  if (market === null) return { available: false, reason: "market_unknown" };
  if (market === "US" && !LEGAL_FLAGS.chat_check_us) return { available: false, reason: "market_not_released" };
  // [resolveMarket] answers only when the family's zone was set and agrees with its region, so the zone may name the country.
  const open = released.some((place) => place === market || timeZoneIsIn(place, signals.timezone));
  return open ? { available: true } : { available: false, reason: "market_not_released" };
}

/**
 * Karim, 1 Jan 2027: no data of a family in the US, the EU or the UK is ever used to train or test OSRA's AI. So
 * those three have no switch: they are not in the list, and no environment variable or release flag adds them.
 */
export const AI_LEARNING_MARKETS: readonly Market[] = Object.freeze(["OTHER", "PK"] as const);

/**
 * Whether this family's country is open for AI learning. Every place that offers the box, saves a yes, stores a message
 * or exports one asks here. A region or a time zone in a closed market is enough to close it, and so is a family whose
 * place is unknown or contradictory. `jurisdictions` are further places that must not be closed ones (the child's consent
 * record). Like message previews this also holds on the test server, so it can be tested there.
 */
export function aiLearningCountryOpen(
  signals: MarketSignals | null | undefined,
  jurisdictions: readonly (string | null | undefined)[] = [],
): boolean {
  return everyPlaceIn(AI_LEARNING_MARKETS, signals, jurisdictions);
}

function everyPlaceIn(
  markets: readonly Market[], signals: MarketSignals | null | undefined, jurisdictions: readonly (string | null | undefined)[],
): boolean {
  if (!signals) return false;
  const market = resolveMarket(signals);
  if (market === null || !markets.includes(market)) return false;
  return jurisdictions.every((place) => (markets as readonly string[]).includes(place?.trim().toUpperCase() ?? ""));
}

/**
 * Where parents' votes may be counted. A list of its own: Karim may add the EU and the UK here after the lawyer's answer,
 * and that never opens training there.
 */
export const VOTE_COUNT_MARKETS: readonly Market[] = Object.freeze(["OTHER", "PK"] as const);

export function voteCountCountryOpen(
  signals: MarketSignals | null | undefined,
  jurisdictions: readonly (string | null | undefined)[] = [],
): boolean {
  return everyPlaceIn(VOTE_COUNT_MARKETS, signals, jurisdictions);
}

export function voteCountsReleased(env: NodeJS.ProcessEnv = process.env): boolean {
  return !releaseGatesEnforced(env) || LEGAL_FLAGS.ai_vote_counts;
}

/** The box may be shown and a yes may be saved. Consent and the country are separate checks. */
export function aiLearningBoxReleased(env: NodeJS.ProcessEnv = process.env): boolean {
  return !releaseGatesEnforced(env) || LEGAL_FLAGS.ai_learning_box;
}

/** Messages may be stored and exported for AI learning. The box can be released long before this. */
export function aiLearningCollectionReleased(env: NodeJS.ProcessEnv = process.env): boolean {
  return !releaseGatesEnforced(env) || LEGAL_FLAGS.ai_learning_collection;
}

/** Activity rows OSRA Kids Full sends from the phone's call list, its text messages and WhatsApp call notifications. */
export const CALL_AND_TEXT_TYPES: readonly string[] = ["call", "sms"];

/**
 * Whether calls and text messages may be stored for this family. The United States is out. As in [childGate], the
 * signals need not agree: a US region or a US time zone is enough. A family that cannot be read is closed. Like
 * message previews this also holds on the test server, so it can be tested there.
 */
export function callAndTextListOpen(signals: MarketSignals | null | undefined): boolean {
  if (!signals) return false;
  return signals.region?.trim().toUpperCase() !== "US" && zoneMarket(signals) !== "US";
}

/** Neutral codes: neither says why, because the answer also reaches the child's phone. */
export type ChildGateReason = "not_yet_available" | "monitoring_ended";

/** The family's zone, or null while only the column's default is there. */
export function familyZone(signals: Pick<MarketSignals, "timezone" | "timezoneSource">): string | null {
  const set = signals.timezoneSource === "device" || signals.timezoneSource === "parent";
  return set ? signals.timezone ?? null : null;
}

/**
 * Whether OSRA may process this child's data at all.
 * - A child without a date of birth is closed: the date is never guessed.
 * - A child is closed from the start of their 18th birthday (Terms section 3).
 * - A child under 13 is closed when any signal says US (Schedule 3, D2). The signals need not
 *   agree: a US time zone on an "OTHER" family is enough.
 * The day is the one in the family's time zone. A family without a set zone gets the safe side of both rules.
 */
export function childGate(
  birthDate: Date | null | undefined,
  signals: MarketSignals,
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): ChildGateReason | null {
  if (!releaseGatesEnforced(env)) return null;
  const age = ageBounds(birthDate, familyZone(signals), now);
  if (age === null) return "not_yet_available";
  if (age.oldest >= ADULT_AGE) return "monitoring_ended";
  const mayBeUs = signals.region?.trim().toUpperCase() === "US" || zoneMarket(signals) === "US";
  if (mayBeUs && !US_UNDER_13_PAIRING_RELEASED && age.youngest < US_CONSENT_AGE) {
    return "not_yet_available";
  }
  return null;
}

/** Whether the family's zone alone closes this child: without it the child would be open. */
export function closedByTimeZone(birthDate: Date | null, family: MarketSignals): boolean {
  return childGate(birthDate, family) !== null
    && childGate(birthDate, { region: family.region, timezone: null, timezoneSource: "default" }) === null;
}

/** [childGate] for a stored child. A child or family that cannot be read is closed. */
export async function childGateFor(
  childId: string,
  db: Pick<Prisma.TransactionClient, "child"> = prisma,
  now: Date = new Date(),
): Promise<ChildGateReason | null> {
  if (!releaseGatesEnforced()) return null;
  const child = await db.child.findUnique({
    where: { id: childId },
    select: { birthDate: true, family: { select: { region: true, timezone: true, timezoneSource: true } } },
  });
  if (!child?.family) return "not_yet_available";
  return childGate(child.birthDate, child.family, now);
}

/**
 * How protection ended for a child the age gate closes, or null when that is no real end: a child without a date of
 * birth, or one who was never open. `lib/consent.ts` explains the kinds.
 */
export async function gateEndKind(childId: string, reason: ChildGateReason): Promise<"final" | "pause" | null> {
  const child = await prisma.child.findUnique({
    where: { id: childId },
    select: { birthDate: true, protectionEndConfirmedAt: true, family: { select: { region: true, timezone: true, timezoneSource: true } } },
  });
  if (!child?.family) return null;
  if (child.protectionEndConfirmedAt) return "final";
  if (child.family.timezoneSource === "device" && closedByTimeZone(child.birthDate, child.family)) return "pause";
  return reason === "monitoring_ended" ? "final" : null;
}

/**
 * The moment a 13th birthday opened this child, or null when no birthday did: outside the US rule, or still closed.
 * Nobody writes that moment down, so it is worked out from the date: closed a day and a half before the day begins
 * in UTC, open by the end of it everywhere. Exact to the minute, and the same at every call.
 */
export function openedByBirthday(
  birthDate: Date | null | undefined,
  signals: MarketSignals,
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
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
  return new Date(from + open * 60_000);
}

/** When protection last started again for a child, by a parent's act or by a birthday; null when it never stopped. */
export function lastNewStart(
  child: { birthDate: Date | null; protectionRestartedAt: Date | null; family: MarketSignals | null },
  now: Date = new Date(),
): Date | null {
  const birthday = child.family ? openedByBirthday(child.birthDate, child.family, now) : null;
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
    select: { birthDate: true, protectionRestartedAt: true, family: { select: { region: true, timezone: true, timezoneSource: true } } },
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
    select: { id: true, birthDate: true, protectionRestartedAt: true, family: { select: { region: true, timezone: true, timezoneSource: true } } },
  });
  const known = new Map((children ?? []).map((c) => [c.id, c]));
  for (const id of childIds) {
    const child = known.get(id);
    if (releaseGatesEnforced() && (!child?.family || childGate(child.birthDate, child.family, now) !== null)) result.set(id, "closed");
    else if (child?.family && childGate(child.birthDate, child.family, new Date(now.getTime() - BIRTHDAY_GRACE_MS)) !== null) result.set(id, now);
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
