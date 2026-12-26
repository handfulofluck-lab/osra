import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { storeAlertOnce } from "./alerts.js";
import { withByName } from "./actingAdult.js";
import { deviceLifecycleLockKey, enqueueDeviceCommand } from "./deviceCommands.js";
import { isValidTimeZone, utcOffsetMinutes } from "./digestSchedule.js";

/**
 * #1133: a computer's rules follow the time zone it was paired in. When the computer's own zone is changed, the parents
 * who may change this child's rules are asked: switch to the new zone, or keep the old one. The computer reports what it
 * says and what it follows; only a parent's answer sets what it should follow, and it gets that with its rules.
 */
export const COMPUTER_ZONE_CHANGED = "computer_zone_changed";

/** At most one alert an hour for each computer, about the zone that counts then. The question itself is always current. */
export const ZONE_ALERT_EVERY_MS = 60 * 60_000;

/** Zones that Windows has and the runtime's own list leaves out: UTC, and fixed offsets such as "UTC-11". */
const FIXED_OFFSET = /^Etc\/GMT[+-]\d{1,2}$/;
const KNOWN_ZONES: ReadonlySet<string> = new Set([...Intl.supportedValuesOf("timeZone"), "UTC"]);

/** The runtime answers with some old names. The Parent app knows these zones by the new one. */
const TODAYS_NAME: Readonly<Record<string, string>> = {
  "Asia/Calcutta": "Asia/Kolkata",
  "Asia/Katmandu": "Asia/Kathmandu",
  "Asia/Rangoon": "Asia/Yangon",
  "Asia/Saigon": "Asia/Ho_Chi_Minh",
  "Europe/Kiev": "Europe/Kyiv",
  "America/Buenos_Aires": "America/Argentina/Buenos_Aires",
};

/** One name for each zone of the server's own list, or null for anything else. */
export function knownZone(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 64 || !isValidTimeZone(raw)) return null;
  const zone = new Intl.DateTimeFormat("en-CA", { timeZone: raw }).resolvedOptions().timeZone;
  if (!KNOWN_ZONES.has(zone) && !FIXED_OFFSET.test(zone)) return null;
  return TODAYS_NAME[zone] ?? zone;
}

export interface ComputerZoneState {
  /** What the computer's clock says now. */
  currentZone: string;
  /** What the computer says its rules follow. */
  followedZone: string;
  /** What a parent has answered; it counts before [followedZone]. */
  chosenZone: string | null;
  /** What the rules followed before the last "use", for a parent who answers "keep" after another one's "use". */
  previousZone: string | null;
  /** The zones a parent has said "keep" to. They don't ask again. */
  keptAgainst: string[];
}

/** Two zones with the same clock all year. Between them no bedtime and no limit moves, so there is nothing to ask. */
function sameClock(a: string, b: string, now: Date): boolean {
  if (a === b) return true;
  return Array.from({ length: 12 }, (_, month) => new Date(Date.UTC(now.getUTCFullYear(), month, 15)))
    .every((at) => utcOffsetMinutes(at, a) === utcOffsetMinutes(at, b));
}

export const zoneToFollow = (state: ComputerZoneState): string => state.chosenZone ?? state.followedZone;

/** The zone of the computer's clock while it isn't the clock its rules follow, or null while the two agree. */
const otherZone = (state: ComputerZoneState, now: Date): string | null =>
  sameClock(state.currentZone, zoneToFollow(state), now) ? null : state.currentZone;

/** The zone a parent is asked about, or null when there is nothing to ask. */
export function askedZone(state: ComputerZoneState, now: Date = new Date()): string | null {
  return state.keptAgainst.includes(state.currentZone) ? null : otherZone(state, now);
}

/**
 * Windows has one zone for several countries, so a computer in Kuwait reports Riyadh. Where the family's own zone has the
 * same clock all year, parents read that one.
 */
function shownZone(zone: string, family: { timezone: string; timezoneSource: string }, now: Date): string {
  const own = family.timezoneSource === "default" ? null : knownZone(family.timezone);
  return own && sameClock(own, zone, now) ? own : zone;
}

/** The offsets are today's, in minutes: the Parent app knows only the zones of its own list. */
export interface ComputerZoneQuestion {
  asked: string; now: string; follows: string; nowOffset: number; followsOffset: number; kept?: true;
}

/**
 * What the Parent app reads: the zone to answer about, and the two names it shows. `kept`: a parent has said "keep", so
 * nothing is asked, but the way to the new zone stays open while the clocks differ. Null: the clocks agree.
 */
export function computerZoneQuestion(
  state: ComputerZoneState | null | undefined,
  family: { timezone: string; timezoneSource: string },
  now: Date = new Date(),
): ComputerZoneQuestion | null {
  const asked = state ? otherZone(state, now) : null;
  if (!state || !asked) return null;
  const shown = { now: shownZone(asked, family, now), follows: shownZone(zoneToFollow(state), family, now) };
  return {
    asked, ...shown, nowOffset: utcOffsetMinutes(now, shown.now), followsOffset: utcOffsetMinutes(now, shown.follows),
    ...(state.keptAgainst.includes(asked) ? { kept: true as const } : {}),
  };
}

export interface ZoneDevice { id: string; childId: string; platform: string }

const lock = (tx: Prisma.TransactionClient, deviceId: string) =>
  tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(deviceId)}))`;

/** The city of a zone, for the English text that an older Parent app shows. */
const city = (zone: string) => (zone.split("/").pop() ?? zone).replaceAll("_", " ");

function tellApps(familyId: string, device: ZoneDevice): void {
  void publishFamilyEvent(familyId, {
    type: COMPUTER_ZONE_CHANGED, payload: { deviceId: device.id, childId: device.childId },
  }).catch((err) => console.warn(`[zone] publish failed device=${device.id} errorKind=${err instanceof Error ? err.name : "Error"}`));
}

/**
 * The part of a check-in about the clock. It never sets what the computer should follow. Anything that isn't a zone of the
 * list is ignored, so it costs nothing else of the check-in.
 */
export async function recordComputerZone(device: ZoneDevice, report: unknown, now: Date = new Date()): Promise<void> {
  if (device.platform !== "windows" || typeof report !== "object" || report === null) return;
  const currentZone = knownZone((report as Record<string, unknown>).now);
  const followedZone = knownZone((report as Record<string, unknown>).follows);
  if (!currentZone || !followedZone) return;

  const changes = (row: Awaited<ReturnType<typeof prisma.computerZone.findUnique>>) => {
    const next = { chosenZone: null, previousZone: null, keptAgainst: [], ...row, currentZone, followedZone };
    const asked = askedZone(next, now);
    const alertedAt = row?.alertedAt ?? null;
    const due = asked !== null && asked !== (row?.alertedZone ?? null) &&
      (alertedAt === null || now.getTime() - alertedAt.getTime() >= ZONE_ALERT_EVERY_MS);
    // A zone that no longer asks may ask with an alert when it comes back.
    const alertedZone = due ? asked : asked === null ? null : row?.alertedZone ?? null;
    const same = row !== null && row.currentZone === currentZone && row.followedZone === followedZone && row.alertedZone === alertedZone;
    return { next, asked, due, same, data: { currentZone, followedZone, alertedZone, ...(due ? { alertedAt: now } : {}) } };
  };
  // Almost every check-in repeats the last one: one read, no lock.
  if (changes((await prisma.computerZone.findUnique({ where: { deviceId: device.id } })) ?? null).same) return;

  const outcome = await prisma.$transaction(async (tx) => {
    await lock(tx, device.id);
    const row = (await tx.computerZone.findUnique({ where: { deviceId: device.id } })) ?? null;
    const { next, asked, due, same, data } = changes(row);
    if (same) return null;
    await tx.computerZone.upsert({ where: { deviceId: device.id }, create: { deviceId: device.id, keptAgainst: [], ...data }, update: data });
    const child = await tx.child.findUnique({
      where: { id: device.childId },
      select: { familyId: true, family: { select: { timezone: true, timezoneSource: true } } },
    });
    if (!child) return null;
    if (!due || !asked) return { familyId: child.familyId, alert: null };
    const shown = computerZoneQuestion(next, child.family, now)!;
    const alert = await storeAlertOnce({
      childId: device.childId,
      familyId: child.familyId,
      deviceId: device.id,
      severity: "warning",
      category: "tamper",
      title: "The time zone on this computer was changed",
      body: `The computer now says ${city(shown.now)}. Bedtime and time limits still follow ${city(shown.follows)}. ` +
        "If you've moved or are traveling, use the new time zone. If not, keep the old one.",
      bodyKey: "alertBodyComputerZone",
      params: { newZone: shown.now, oldZone: shown.follows, newOffset: shown.nowOffset, oldOffset: shown.followsOffset },
      metadata: { type: COMPUTER_ZONE_CHANGED },
    }, tx);
    return { familyId: child.familyId, alert };
  });
  if (!outcome) return;
  void outcome.alert?.dispatch().catch(() => undefined);
  tellApps(outcome.familyId, device);
}

export type ZoneAnswer = "use" | "keep";
export type ZoneAnswerOutcome = { ok: true; follows: string } | { ok: false };

/**
 * A parent's answer about [zone]. The last answer counts while the computer still says that zone. Once it says another,
 * the answer is refused: that zone asks its own question.
 */
export async function answerComputerZone(
  device: ZoneDevice & { child: { familyId: string } },
  parent: { id: string; name: string | undefined },
  answer: ZoneAnswer,
  zone: string,
  now: Date = new Date(),
): Promise<ZoneAnswerOutcome> {
  const asked = knownZone(zone);
  const outcome = await prisma.$transaction(async (tx) => {
    await lock(tx, device.id);
    const row = (await tx.computerZone.findUnique({ where: { deviceId: device.id } })) ?? null;
    if (!row || !asked || row.currentZone !== asked) return null;
    const before = zoneToFollow(row);
    // Without an earlier zone the computer has always followed this one: nothing was asked.
    if (before === asked && row.previousZone === null) return null;
    const follows = answer === "use" ? asked : before === asked ? row.previousZone! : before;
    const data = answer === "use"
      ? { chosenZone: asked, previousZone: before === asked ? row.previousZone : before, keptAgainst: [] }
      : { chosenZone: follows, keptAgainst: [...row.keptAgainst.filter((kept) => kept !== asked), asked] };
    await tx.computerZone.update({ where: { deviceId: device.id }, data: { ...data, alertedZone: null } });
    // Two answers in one moment are written down in the order in which they counted.
    const last = await tx.computerZoneAnswer.findFirst({
      where: { deviceId: device.id }, orderBy: { answeredAt: "desc" }, select: { answeredAt: true },
    });
    const answeredAt = last && last.answeredAt >= now ? new Date(last.answeredAt.getTime() + 1) : now;
    await tx.computerZoneAnswer.create({
      data: {
        deviceId: device.id, askedZone: asked, answer, followsZone: follows,
        actorName: parent.name ?? "", actorParentId: parent.id, answeredAt,
      },
    });
    // The question is answered for every parent.
    const open = await tx.alert.findMany({
      where: { deviceId: device.id, category: "tamper", acknowledged: false, metadata: { path: ["type"], equals: COMPUTER_ZONE_CHANGED } },
      select: { id: true },
    });
    const alerts = [];
    for (const { id } of open) alerts.push(await tx.alert.update({ where: { id }, data: { acknowledged: true } }));
    return { follows, alerts };
  });
  if (!outcome) return { ok: false };
  // Its next reading of the rules brings the zone anyway; this wakes it now.
  await enqueueDeviceCommand(device.id, "rules_updated", withByName({ reason: "computer_zone" }, parent.name));
  for (const payload of outcome.alerts) {
    void publishFamilyEvent(device.child.familyId, { type: "alert", payload, ts: now.toISOString() }).catch(() => undefined);
  }
  tellApps(device.child.familyId, device);
  return { ok: true, follows: outcome.follows };
}

/** What goes to this computer with its rules; nothing before a parent has answered. */
export async function computerZoneForRules(deviceId: string | undefined): Promise<{ computerTimeZone?: string }> {
  if (!deviceId) return {};
  const row = await prisma.computerZone.findUnique({ where: { deviceId }, select: { chosenZone: true } });
  return row?.chosenZone ? { computerTimeZone: row.chosenZone } : {};
}

/** [computerZoneQuestion] as a field of the device a parent reads. */
export function withComputerZoneQuestion(
  state: ComputerZoneState | null | undefined, family: { timezone: string; timezoneSource: string },
): { timeZoneQuestion?: ComputerZoneQuestion } {
  const question = computerZoneQuestion(state, family);
  return question ? { timeZoneQuestion: question } : {};
}
