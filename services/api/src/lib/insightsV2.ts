import { prisma } from "../db.js";
import { isHomeScreenLauncher, isSocialConcernSeverity, socialConcernWhere } from "./activitySummary.js";
import { isAutoBlockedAppDomainHidden } from "./appDomains.js";
import { effectiveDeviceStatus } from "./deviceStatus.js";
import { isValidTimeZone, localParts } from "./digestSchedule.js";
import { hostOf, isExcludedSiteHost } from "./siteNames.js";
import {
  dayKey,
  readFamilyUsageCalendar,
  readStoredUsageRowsForSeries,
  recordedUsageDayDetail,
  recordedUsageWindow,
  usageCalendarDayStartUtc,
  usageDay,
  utcDay,
} from "./usageModel.js";

export type AppCategory =
  | "social"
  | "video"
  | "games"
  | "browsing"
  | "learning"
  | "communication"
  | "other";

export interface InsightsAppEntry {
  packageId: string;
  name: string;
  category: AppCategory;
  minutes: number;
  todayMinutes: number;
  dailyLimitMinutes: number | null;
}

export interface InsightsCategoryRollup {
  category: AppCategory;
  minutes: number;
  sharePct: number;
  appCount: number;
  apps: InsightsAppEntry[];
}

export interface InsightsTrendPoint {
  day: string;
  minutes: number;
  limitMinutes: number;
}

export interface InsightsDailyLimitRing {
  usedMinutes: number;
  limitMinutes: number;
  bonusMinutes: number;
  effectiveLimitMinutes: number;
}

export interface InsightsAppLimitRing {
  packageId: string;
  name: string;
  category: AppCategory;
  usedMinutes: number;
  limitMinutes: number;
}

export type InsightsTimelineKind =
  | "app_usage"
  | "web"
  | "blocked_web"
  | "social"
  | "call"
  | "sms"
  | "lock_period";

export interface InsightsTimelineItem {
  id: string;
  ts: string;
  kind: InsightsTimelineKind;
  category: AppCategory;
  title: string;
  minutes: number | null;
  blocked: boolean;
  severity: string | null;
}

export interface ChildInsightsV2 {
  childId: string;
  days: number;
  totalAppMinutes: number;
  avgDailyMinutes: number;
  categories: InsightsCategoryRollup[];
  apps: InsightsAppEntry[];
  trend: InsightsTrendPoint[];
  limitRings: {
    daily: InsightsDailyLimitRing;
    apps: InsightsAppLimitRing[];
  };
  timeline: InsightsTimelineItem[];
  /** Only for a reader without `social`: the list is empty because it is held back, not because nothing happened. */
  timelineWithheld?: true;
  summary: {
    totalAppMinutes: number;
    urlVisits: number;
    topBlockedDomains?: Array<{ domain: string; count: number }>;
    socialConcerns: number;
    calls: number;
    sms: number;
  };
}

const MS_PER_DAY = 86_400_000;
const NO_DAILY_LIMIT_MINUTES = 1440;
const DEFAULT_DAILY_LIMIT_MINUTES = 180;
const DEFAULT_WEEKEND_LIMIT_MINUTES = 300;
const TIMELINE_LIMIT = 50;
const TOP_BLOCKED_LIMIT = 8;

const CATEGORY_MATCHERS: ReadonlyArray<{ category: AppCategory; tokens: readonly string[] }> = [
  {
    category: "social",
    tokens: [
      "instagram",
      "tiktok",
      "musically",
      "ugc.trill",
      "snapchat",
      "twitter",
      "com.x.android",
      "reddit",
      "facebook.katana",
      "facebook.lite",
      "pinterest",
      "threads",
      "barcelona",
      "tumblr",
      "bereal",
      "likee",
    ],
  },
  {
    category: "communication",
    tokens: [
      "whatsapp",
      "telegram",
      "discord",
      "facebook.orca",
      "messenger",
      "jp.naver.line",
      "viber",
      "signal",
      "skype",
      "zoom",
      "teams",
      "facetime",
      "imessage",
      "apps.messaging",
      "messages",
      "dialer",
    ],
  },
  {
    category: "video",
    tokens: [
      "youtube",
      "netflix",
      "disneyplus",
      "primevideo",
      "hulu",
      "twitch",
      "spotify",
      "soundcloud",
      "shahid",
      "starzplay",
      "vlc",
      "mxplayer",
      "peacock",
      "apple.music",
    ],
  },
  {
    category: "games",
    tokens: [
      "roblox",
      "minecraft",
      "mojang",
      "tencent.ig",
      "pubg",
      "supercell",
      "clash",
      "brawlstars",
      "freefire",
      "garena",
      "fortnite",
      "epicgames",
      "amongus",
      "innersloth",
      "candycrush",
      "subway",
      "gameloft",
      "niantic",
      "pokemon",
      "genshin",
      "mihoyo",
      "hoyoverse",
      "chess",
      "ludo",
      "stumble",
      "miniclip",
      "play.games",
    ],
  },
  {
    category: "browsing",
    tokens: [
      "chrome",
      "firefox",
      "mozilla",
      "safari",
      "opera",
      "brave",
      "emmx",
      "edge",
      "duckduckgo",
      "sbrowser",
      "browser",
      "ucmobile",
      "vivaldi",
    ],
  },
  {
    category: "learning",
    tokens: [
      "khanacademy",
      "khan academy",
      "duolingo",
      "classroom",
      "quizlet",
      "photomath",
      "coursera",
      "udemy",
      "edx",
      "brilliant",
      "scratch",
      "wikipedia",
      "kindle",
      "audible",
      "notion",
      "anki",
      "brainpop",
      "ixl",
      "schoology",
      "seesaw",
      "apps.docs",
      "reading",
      "learning",
      "study",
      "math",
      "quran",
      "madrasa",
    ],
  },
];

/** Deterministic app-to-category classifier used for Insights v2 donuts and category views. */
export function classifyAppCategory(packageId: string, displayName?: string): AppCategory {
  const pkg = packageId.trim().toLowerCase();
  const label = (displayName ?? "").trim().toLowerCase();
  const haystack = label && label !== pkg ? `${pkg} ${label}` : pkg;
  if (!haystack) return "other";
  if (label === "x" || label === "x (twitter)") return "social";
  if (label === "line") return "communication";
  for (const matcher of CATEGORY_MATCHERS) {
    for (const token of matcher.tokens) {
      if (haystack.includes(token)) return matcher.category;
    }
  }
  return "other";
}

function asRecord(payload: unknown): Record<string, unknown> {
  return payload && typeof payload === "object" ? (payload as Record<string, unknown>) : {};
}

interface ParsedAppRule {
  packageId: string;
  appName: string;
  action: string;
  dailyLimitMinutes: number | null;
}

function parseAppRules(raw: unknown): ParsedAppRule[] {
  if (!Array.isArray(raw)) return [];
  const rules: ParsedAppRule[] = [];
  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const r = item as Record<string, unknown>;
    const packageId = typeof r.packageId === "string" ? r.packageId.trim() : "";
    const appName = typeof r.appName === "string" ? r.appName.trim() : "";
    const action = typeof r.action === "string" ? r.action : "allow";
    const dailyLimitMinutes =
      typeof r.dailyLimitMinutes === "number" && Number.isFinite(r.dailyLimitMinutes) && r.dailyLimitMinutes > 0
        ? Math.round(r.dailyLimitMinutes)
        : null;
    if (!packageId && !appName) continue;
    rules.push({
      packageId: packageId || appName,
      appName: appName || packageId,
      action,
      dailyLimitMinutes,
    });
  }
  return rules;
}

function limitForIsoDay(dayIso: string, weekdayLimit: number, weekendLimit: number, schoolDays?: number[]): number {
  const parsed = new Date(`${dayIso}T00:00:00Z`);
  if (Number.isNaN(parsed.getTime())) return weekdayLimit;
  if (!schoolDays) return parsed.getUTCDay() === 0 || parsed.getUTCDay() === 6 ? weekendLimit : weekdayLimit;
  if (weekdayLimit <= 0) return 0;
  const isoDay = parsed.getUTCDay() || 7;
  return !schoolDays.includes(isoDay) && weekendLimit > 0 ? weekendLimit : weekdayLimit;
}

async function acknowledgedDailyExtraTime(childId: string, now: Date): Promise<number> {
  const child = await prisma.child.findUnique({
    where: { id: childId },
    select: {
      family: { select: { timezone: true } },
      devices: {
        where: { pairedAt: { not: null } },
        orderBy: [{ lastSeen: "desc" }, { id: "asc" }],
        select: { id: true, platform: true, status: true, lastSeen: true, protectionRemovedAt: true },
      },
    },
  });
  const devices = child?.devices ?? [];
  const nonIos = devices.filter((device) => device.platform.toLowerCase() !== "ios");
  // Match the Home card's primary-device preference. Each grant is fanned out to
  // every device, so summing every device's acknowledgments would multiply it.
  const candidates = nonIos.length > 0 ? nonIos : devices;
  const primary = candidates.find((device) => effectiveDeviceStatus(device, now) === "online") ?? candidates[0];
  if (!primary) return 0;

  const familyZone = child?.family?.timezone;
  const zone = familyZone && isValidTimeZone(familyZone) ? familyZone : "UTC";
  const today = localParts(now, zone).date;
  const grants = await prisma.deviceCommand.findMany({
    where: {
      deviceId: primary.id,
      type: "bonus_time",
      status: "acked",
      // The index on deviceId/createdAt bounds the query. The calendar check below
      // handles local midnight, including days whose length changes with DST.
      createdAt: { gte: new Date(now.getTime() - 2 * MS_PER_DAY), lte: now },
      OR: [{ ackedAt: { lte: now } }, { ackedAt: null }],
    },
    select: { createdAt: true, payload: true },
  });

  let minutes = 0;
  for (const grant of grants) {
    if (localParts(grant.createdAt, zone).date !== today) continue;
    const payload = grant.payload;
    if (!payload || typeof payload !== "object" || Array.isArray(payload)) continue;
    const raw = payload.minutes;
    const amount = typeof raw === "string" && /^\d+$/.test(raw) ? Number(raw) : raw;
    if (typeof amount !== "number" || !Number.isSafeInteger(amount) || amount <= 0) continue;
    minutes += Math.min(amount, NO_DAILY_LIMIT_MINUTES - minutes);
    if (minutes === NO_DAILY_LIMIT_MINUTES) break;
  }
  return minutes;
}

/**
 * Build the complete Insights v2 payload for one child over the trailing `days` window.
 *
 * Preserves the exact privacy & authorization invariants of `/v1/reports/*`:
 * - When `siteNames` is false or `includeSocial` is false, `webVisit.findMany` is never called
 *   and zero hostnames appear in `timeline` or `summary.topBlockedDomains`.
 * - When `includeSocial` is false, `timeline` is empty and `timelineWithheld` says so: its rows are the single
 *   events that `GET /v1/reports/activity` refuses the same reader (ADR-0014 amendment, decision 2). The sums per
 *   app and day stay. `summary.topBlockedDomains` is omitted (matching `GET /v1/reports/summary`).
 * - Reconciles durable `AppUsageDaily` rollups with `ActivityEvent` using `Math.max` so batches
 *   that wrote both tables are never double-counted.
 */
export async function buildChildInsights(
  childId: string,
  days: number,
  options: { siteNames?: boolean; includeSocial?: boolean; now?: Date } = {},
): Promise<ChildInsightsV2> {
  const now = options.now ?? new Date();
  const calendar = await readFamilyUsageCalendar(childId);
  const today = usageDay(now, calendar?.timeZone);
  const localStart = calendar?.startDay ?? today;
  const todayKey = dayKey(today);
  const since = new Date(now.getTime() - days * MS_PER_DAY);
  const siteNames = options.siteNames === true;
  const includeSocial = options.includeSocial !== false;
  const readWeb = siteNames && includeSocial;

  // Stored window with identity retained until eligible app_usage events are reconciled (ADR-0074).
  const stored = await readStoredUsageRowsForSeries(childId, days, now, calendar);
  const firstDayStart = usageCalendarDayStartUtc(new Date(`${stored.dates[0]}T00:00:00.000Z`), calendar?.timeZone);
  const recordedFetchStart = new Date(Math.min(since.getTime(), firstDayStart.getTime()));

  const [rawEvents, recordedRawEvents, deviceApps, ruleSet, bonusMinutes, webRows, socialRows] = await Promise.all([
    prisma.activityEvent.findMany({ where: { childId, ts: { gte: since } } }),
    prisma.activityEvent.findMany({
      where: { childId, type: "app_usage", ts: { gte: recordedFetchStart, lte: now } },
      select: { ts: true, payload: true, usageLocalDay: true, deviceId: true },
    }),
    prisma.deviceApp.findMany({ where: { device: { childId } }, select: { packageId: true, label: true } }),
    prisma.ruleSet.findUnique({ where: { childId } }),
    acknowledgedDailyExtraTime(childId, now),
    readWeb
      ? prisma.webVisit.findMany({
          where: { childId, ts: { gte: since } },
          select: { id: true, ts: true, domain: true, blocked: true },
          orderBy: { ts: "desc" },
          take: 200,
        })
      : Promise.resolve([]),
    includeSocial
      ? prisma.socialEvent.findMany({
          where: socialConcernWhere(childId, since),
          select: { id: true, app: true, severity: true, createdAt: true },
          orderBy: { createdAt: "desc" },
          take: 100,
        })
      : Promise.resolve([]),
  ]);

  const events = (rawEvents ?? []) as Array<{ id?: string; ts: Date | string; type: string; payload: unknown; usageLocalDay?: Date | null }>;
  const appRules = parseAppRules(ruleSet?.appRules);

  // Build packageId <-> displayName lookup from DeviceApp and RuleSet.appRules.
  // Keep canonical packageId identity; only map a legacy display label back to a
  // packageId when that label maps uniquely to a single package.
  const labelByPackage = new Map<string, string>();
  const knownPackageByLower = new Map<string, string>();
  const packagesByLowerLabel = new Map<string, Set<string>>();

  const registerPackage = (pkg: string, lbl?: string) => {
    if (!pkg) return;
    const pkgLower = pkg.toLowerCase();
    const canonicalPkg = knownPackageByLower.get(pkgLower) ?? pkg;
    if (!knownPackageByLower.has(pkgLower)) knownPackageByLower.set(pkgLower, canonicalPkg);
    if (lbl && lbl !== canonicalPkg) {
      if (!labelByPackage.has(canonicalPkg)) labelByPackage.set(canonicalPkg, lbl);
      const lblLower = lbl.toLowerCase();
      const set = packagesByLowerLabel.get(lblLower) ?? new Set<string>();
      set.add(canonicalPkg);
      packagesByLowerLabel.set(lblLower, set);
    }
  };

  for (const row of (deviceApps ?? []) as Array<{ packageId?: string; label?: string }>) {
    const pkg = typeof row?.packageId === "string" ? row.packageId.trim() : "";
    const lbl = typeof row?.label === "string" ? row.label.trim() : "";
    registerPackage(pkg, lbl);
  }
  for (const rule of appRules) {
    registerPackage(rule.packageId, rule.appName);
  }

  const resolveApp = (raw: string): { key: string; packageId: string; name: string } => {
    const trimmed = raw.trim() || "unknown";
    const lower = trimmed.toLowerCase();
    const exactPkg = knownPackageByLower.get(lower);
    if (exactPkg) {
      const name = labelByPackage.get(exactPkg) ?? exactPkg;
      return { key: `pkg:${exactPkg.toLowerCase()}`, packageId: exactPkg, name };
    }
    const matchingPkgs = packagesByLowerLabel.get(lower);
    if (matchingPkgs && matchingPkgs.size === 1) {
      const [uniquePkg] = matchingPkgs;
      const name = labelByPackage.get(uniquePkg) ?? trimmed;
      return { key: `pkg:${uniquePkg.toLowerCase()}`, packageId: uniquePkg, name };
    }
    return { key: `raw:${lower}`, packageId: trimmed, name: trimmed };
  };

  // Track app metadata and per-(app, UTC day) minutes from both sources so
  // overlap reconciliation runs at the (app, UTC day) boundary before summing.
  const appMeta = new Map<string, { packageId: string; name: string }>();
  const ensureMeta = (raw: string): string => {
    const resolved = resolveApp(raw);
    if (!appMeta.has(resolved.key)) {
      appMeta.set(resolved.key, { packageId: resolved.packageId, name: resolved.name });
    }
    return resolved.key;
  };

  const addAppDay = (
    target: Map<string, Map<string, number>>,
    appKey: string,
    dKey: string,
    minutes: number,
  ) => {
    if (minutes <= 0) return;
    let byDay = target.get(appKey);
    if (!byDay) {
      byDay = new Map<string, number>();
      target.set(appKey, byDay);
    }
    byDay.set(dKey, (byDay.get(dKey) ?? 0) + minutes);
  };

  // Eligible app_usage events for recorded time and attributed app lists (ADR-0074).
  const storedDateSet = new Set(stored.dates);
  const recordedEventsByDate = new Map<string, Array<{ app: string; minutes: number; deviceId?: string | null }>>();
  const recordedEventInputs = (recordedRawEvents ?? []) as Array<{
    ts: Date | string; type?: string; payload: unknown; usageLocalDay?: Date | null; deviceId?: string | null;
  }>;
  for (const event of recordedEventInputs) {
    if (event.type !== undefined && event.type !== "app_usage") continue;
    const tsDate = event.ts instanceof Date ? event.ts : new Date(event.ts);
    if (Number.isNaN(tsDate.getTime())) continue;
    const payload = asRecord(event.payload);
    if (payload.live === true) continue;
    const minutes = typeof payload.minutes === "number" && Number.isFinite(payload.minutes) ? Math.max(0, Math.round(payload.minutes)) : 0;
    if (minutes <= 0) continue;
    const rawApp = typeof payload.app === "string" && payload.app.trim() ? payload.app.trim() : "unknown";
    const key = ensureMeta(rawApp);
    const legacyDay = utcDay(tsDate);
    const localDay = usageDay(tsDate, calendar?.timeZone);
    const storedDay = event.usageLocalDay ?? legacyDay;
    const overlapsCutover = calendar && !event.usageLocalDay && (localDay >= localStart || legacyDay >= localStart);
    if (overlapsCutover) continue;
    const dKey = dayKey(storedDay);
    // Family-calendar events contribute only on a stored trend date; legacy events outside the
    // trend dates remain attributed app time but never enter recorded time (Claude 7764978786).
    if (calendar && !storedDateSet.has(dKey)) continue;
    const list = recordedEventsByDate.get(dKey);
    const input = { app: key, minutes, deviceId: event.deviceId ?? "" };
    if (list) list.push(input);
    else recordedEventsByDate.set(dKey, [input]);
  }

  // Per-date recorded-usage day results and internal markers (markers are not exposed on the wire).
  const recordedByDay = new Map<string, number>();
  const recordedDayResults: Array<{ minutes: number; estimate: boolean; mixedIdentity: boolean }> = [];
  const storedAppByDay = new Map<string, Map<string, number>>();
  for (const d of stored.dates) {
    const rawRows = stored.rowsByDay.get(d) ?? [];
    const rows = rawRows.map((r) => ({ app: r.app === "*" ? "*" : ensureMeta(r.app), minutes: r.minutes, deviceId: r.deviceId }));
    for (const row of rawRows) {
      if (row.app === "*" || row.minutes <= 0) continue;
      const key = ensureMeta(row.app);
      addAppDay(storedAppByDay, key, d, row.minutes);
    }
    const detail = recordedUsageDayDetail(rows, recordedEventsByDate.get(d) ?? []);
    recordedByDay.set(d, detail.minutes);
    recordedDayResults.push({ minutes: detail.minutes, estimate: detail.estimate, mixedIdentity: detail.mixedIdentity });
  }
  const eventAppDays = new Map<string, Map<string, number>>();
  for (const [d, list] of recordedEventsByDate) {
    for (const e of list) addAppDay(eventAppDays, e.app, d, e.minutes);
  }

  // Summary counters + timeline items from the unchanged rolling-window events query.
  const visitedHosts = new Set<string>();
  const blockedDomains = new Map<string, number>();
  let calls = 0;
  let sms = 0;

  const timelineItems: InsightsTimelineItem[] = [];
  const seenUrlKeys = new Set<string>();

  for (let idx = 0; idx < events.length; idx += 1) {
    const event = events[idx];
    const tsDate = event.ts instanceof Date ? event.ts : new Date(event.ts);
    if (Number.isNaN(tsDate.getTime())) continue;
    const tsIso = tsDate.toISOString();
    const payload = asRecord(event.payload);
    const id = typeof event.id === "string" && event.id ? event.id : `evt-${idx}`;

    if (event.type === "app_usage") {
      if (payload.live === true) continue;
      const minutes = typeof payload.minutes === "number" && Number.isFinite(payload.minutes) ? Math.max(0, Math.round(payload.minutes)) : 0;
      const rawApp = typeof payload.app === "string" && payload.app.trim() ? payload.app.trim() : "unknown";
      const key = ensureMeta(rawApp);
      const meta = appMeta.get(key)!;
      if (minutes > 0 && includeSocial && !isHomeScreenLauncher(meta.packageId)) {
        timelineItems.push({
          id,
          ts: tsIso,
          kind: "app_usage",
          category: classifyAppCategory(meta.packageId, meta.name),
          title: meta.name,
          minutes,
          blocked: false,
          severity: null,
        });
      }
    } else if (event.type === "lock_period") {
      if (!includeSocial) continue;
      const minutes =
        typeof payload.minutes === "number" && Number.isFinite(payload.minutes)
          ? Math.max(0, Math.round(payload.minutes))
          : null;
      timelineItems.push({
        id,
        ts: tsIso,
        kind: "lock_period",
        category: "other",
        title: typeof payload.reason === "string" && payload.reason.trim() ? payload.reason.trim() : "device_locked",
        minutes,
        blocked: false,
        severity: null,
      });
    } else if (event.type === "url") {
      if (!readWeb) continue;
      const rawHost =
        typeof payload.domain === "string" && payload.domain
          ? payload.domain
          : typeof payload.url === "string"
            ? payload.url
            : "";
      const host = hostOf(rawHost) || (typeof payload.domain === "string" ? payload.domain.trim().toLowerCase() : "");
      if (!host || host === "unknown" || isExcludedSiteHost(host)) continue;
      const blocked = payload.blocked === true;
      if (blocked) {
        blockedDomains.set(host, (blockedDomains.get(host) ?? 0) + 1);
      } else {
        visitedHosts.add(host);
      }
      const dedupeKey = `${Math.floor(tsDate.getTime() / 60_000)}|${host}|${blocked ? "1" : "0"}`;
      seenUrlKeys.add(dedupeKey);
      timelineItems.push({
        id,
        ts: tsIso,
        kind: blocked ? "blocked_web" : "web",
        category: "browsing",
        title: host,
        minutes: null,
        blocked,
        severity: null,
      });
    } else if (event.type === "call") {
      if (!includeSocial) continue;
      calls += 1;
      timelineItems.push({
        id,
        ts: tsIso,
        kind: "call",
        category: "communication",
        title: "call",
        minutes:
          typeof payload.durationMinutes === "number" && Number.isFinite(payload.durationMinutes)
            ? Math.max(0, Math.round(payload.durationMinutes))
            : null,
        blocked: false,
        severity: null,
      });
    } else if (event.type === "sms") {
      if (!includeSocial) continue;
      sms += 1;
      timelineItems.push({
        id,
        ts: tsIso,
        kind: "sms",
        category: "communication",
        title: "sms",
        minutes: null,
        blocked: false,
        severity: null,
      });
    }
  }

  // Fold WebVisit rows only when siteNames && includeSocial.
  if (readWeb) {
    const webBlockedCounts = new Map<string, number>();
    const visits = (webRows ?? []) as Array<{ id?: string; ts?: Date | string; domain?: string; blocked?: boolean }>;
    for (let i = 0; i < visits.length; i += 1) {
      const visit = visits[i];
      const host = hostOf(String(visit?.domain ?? ""));
      if (!host || host === "unknown" || isExcludedSiteHost(host)) continue;
      const blocked = visit.blocked === true;
      if (blocked) {
        webBlockedCounts.set(host, (webBlockedCounts.get(host) ?? 0) + 1);
      } else {
        visitedHosts.add(host);
      }
      const tsDate = visit.ts instanceof Date ? visit.ts : visit.ts ? new Date(visit.ts) : null;
      if (tsDate && !Number.isNaN(tsDate.getTime())) {
        const dedupeKey = `${Math.floor(tsDate.getTime() / 60_000)}|${host}|${blocked ? "1" : "0"}`;
        if (!seenUrlKeys.has(dedupeKey)) {
          seenUrlKeys.add(dedupeKey);
          timelineItems.push({
            id: typeof visit.id === "string" && visit.id ? `web-${visit.id}` : `web-${i}`,
            ts: tsDate.toISOString(),
            kind: blocked ? "blocked_web" : "web",
            category: "browsing",
            title: host,
            minutes: null,
            blocked,
            severity: null,
          });
        }
      }
    }
    for (const [host, count] of webBlockedCounts) {
      blockedDomains.set(host, Math.max(blockedDomains.get(host) ?? 0, count));
    }
  }

  // Fold SocialEvent rows only when includeSocial (metadata only, zero message text).
  // #2518: guard in memory as well as in the DB query so `info` rows never count or enter timeline.
  const socialList = includeSocial
    ? ((socialRows ?? []) as Array<{ id?: string; app?: string; severity?: string; createdAt?: Date | string }>).filter(
        (row) => isSocialConcernSeverity(row?.severity),
      )
    : [];
  const socialConcerns = socialList.length;
  for (let i = 0; i < socialList.length; i += 1) {
    const row = socialList[i];
    const tsDate = row.createdAt instanceof Date ? row.createdAt : row.createdAt ? new Date(row.createdAt) : null;
    if (!tsDate || Number.isNaN(tsDate.getTime())) continue;
    const rawApp = typeof row.app === "string" && row.app.trim() ? row.app.trim() : "social";
    const resolved = resolveApp(rawApp);
    timelineItems.push({
      id: typeof row.id === "string" && row.id ? `soc-${row.id}` : `soc-${i}`,
      ts: tsDate.toISOString(),
      kind: "social",
      category: classifyAppCategory(resolved.packageId, resolved.name),
      title: resolved.name,
      minutes: null,
      blocked: false,
      severity: typeof row.severity === "string" && row.severity ? row.severity : "warning",
    });
  }

  // Map per-app daily limits from RuleSet.appRules.
  const limitByKey = new Map<string, { rule: ParsedAppRule; key: string }>();
  for (const rule of appRules) {
    if (rule.action !== "time_limit" || rule.dailyLimitMinutes === null) continue;
    const key = ensureMeta(rule.packageId);
    limitByKey.set(key, { rule, key });
  }

  // Reconcile attributed app time per (app, date) across the stored window and eligible events.
  const allKeys = new Set<string>([...storedAppByDay.keys(), ...eventAppDays.keys()]);
  const reconciledTodayByApp = new Map<string, number>();
  const apps: InsightsAppEntry[] = [];

  for (const key of allKeys) {
    const rDays = storedAppByDay.get(key);
    const eDays = eventAppDays.get(key);
    const appDays = new Set<string>([...(rDays?.keys() ?? []), ...(eDays?.keys() ?? [])]);
    let minutes = 0;
    for (const d of appDays) {
      const dayMinutes = Math.max(rDays?.get(d) ?? 0, eDays?.get(d) ?? 0);
      if (dayMinutes > 0) minutes += dayMinutes;
    }
    const todayMinutes = Math.max(rDays?.get(todayKey) ?? 0, eDays?.get(todayKey) ?? 0);
    if (todayMinutes > 0) reconciledTodayByApp.set(key, todayMinutes);
    if (minutes <= 0) continue;
    const meta = appMeta.get(key)!;
    // #2518: the home screen launcher is not an app a child uses; omit from "Time by app" and categories
    // while keeping the measured daily total (`recordedWindow.minutes`) unchanged.
    if (isHomeScreenLauncher(meta.packageId)) continue;
    const limit = limitByKey.get(key)?.rule.dailyLimitMinutes ?? null;
    apps.push({
      packageId: meta.packageId,
      name: meta.name,
      category: classifyAppCategory(meta.packageId, meta.name),
      minutes,
      todayMinutes,
      dailyLimitMinutes: limit,
    });
  }
  apps.sort((a, b) => {
    if (b.minutes !== a.minutes) return b.minutes - a.minutes;
    const byName = a.name.localeCompare(b.name);
    return byName !== 0 ? byName : a.packageId.localeCompare(b.packageId);
  });

  // Build daily trend series (oldest first) with weekday/weekend limits.
  const weekdayLimit = ruleSet?.dailyLimitMinutes ?? DEFAULT_DAILY_LIMIT_MINUTES;
  const weekendLimit = ruleSet?.weekendLimitMinutes ?? DEFAULT_WEEKEND_LIMIT_MINUTES;
  const configuredDays = (ruleSet?.schoolDays ?? []).filter((day) => day >= 1 && day <= 7);
  const schoolDays = calendar ? (configuredDays.length ? configuredDays : [1, 2, 3, 4, 5]) : undefined;

  const trend: InsightsTrendPoint[] = stored.dates.map((d) => ({
    day: d,
    minutes: recordedByDay.get(d) ?? 0,
    limitMinutes: limitForIsoDay(d, weekdayLimit, weekendLimit, schoolDays),
  }));

  const mergedPerAppSum = apps.reduce((sum, a) => sum + a.minutes, 0);
  const recordedWindow = recordedUsageWindow(recordedDayResults);
  const totalAppMinutes = recordedWindow.minutes;
  const avgDailyMinutes = days > 0 ? Math.round(totalAppMinutes / days) : 0;

  // Build category rollups for donut & category-sorted view.
  const byCategory = new Map<AppCategory, InsightsAppEntry[]>();
  for (const app of apps) {
    const bucket = byCategory.get(app.category) ?? [];
    bucket.push(app);
    byCategory.set(app.category, bucket);
  }
  const categoryDenominator = mergedPerAppSum > 0 ? mergedPerAppSum : totalAppMinutes;
  const categories: InsightsCategoryRollup[] = [...byCategory.entries()]
    .map(([category, catApps]) => {
      const minutes = catApps.reduce((sum, a) => sum + a.minutes, 0);
      const sharePct = categoryDenominator > 0 ? Math.round((minutes / categoryDenominator) * 100) : 0;
      return {
        category,
        minutes,
        sharePct,
        appCount: catApps.length,
        apps: catApps,
      };
    })
    .sort((a, b) => (b.minutes !== a.minutes ? b.minutes - a.minutes : a.category.localeCompare(b.category)));

  // Daily + per-app limit rings (today's recorded usage vs configured limits).
  const todayUsedMinutes = recordedByDay.get(todayKey) ?? 0;
  const todayLimitMinutes = limitForIsoDay(todayKey, weekdayLimit, weekendLimit, schoolDays);

  const appLimitRings: InsightsAppLimitRing[] = [...limitByKey.values()]
    .map(({ rule, key }) => {
      const meta = appMeta.get(key) ?? { packageId: rule.packageId, name: rule.appName };
      const usedMinutes = reconciledTodayByApp.get(key) ?? 0;
      return {
        packageId: meta.packageId,
        name: meta.name,
        category: classifyAppCategory(meta.packageId, meta.name),
        usedMinutes,
        limitMinutes: rule.dailyLimitMinutes!,
      };
    })
    .sort((a, b) => {
      const ra = a.limitMinutes > 0 ? a.usedMinutes / a.limitMinutes : 0;
      const rb = b.limitMinutes > 0 ? b.usedMinutes / b.limitMinutes : 0;
      if (rb !== ra) return rb - ra;
      const byName = a.name.localeCompare(b.name);
      return byName !== 0 ? byName : a.packageId.localeCompare(b.packageId);
    });

  // Sort timeline newest first and bound its size.
  timelineItems.sort((a, b) => b.ts.localeCompare(a.ts));
  const timeline = timelineItems.slice(0, TIMELINE_LIMIT);

  const summary: ChildInsightsV2["summary"] = {
    totalAppMinutes,
    urlVisits: readWeb ? visitedHosts.size : 0,
    ...(includeSocial
      ? {
          topBlockedDomains: readWeb
            ? [...blockedDomains.entries()]
                .filter(([domain]) => !isAutoBlockedAppDomainHidden(domain, ruleSet))
                .sort((a, b) => b[1] - a[1])
                .slice(0, TOP_BLOCKED_LIMIT)
                .map(([domain, count]) => ({ domain, count }))
            : [],
        }
      : {}),
    socialConcerns,
    calls,
    sms,
  };

  return {
    childId,
    days,
    totalAppMinutes,
    avgDailyMinutes,
    categories,
    apps,
    trend,
    limitRings: {
      daily: {
        usedMinutes: todayUsedMinutes,
        limitMinutes: todayLimitMinutes,
        bonusMinutes,
        effectiveLimitMinutes: todayLimitMinutes > 0
          ? Math.min(NO_DAILY_LIMIT_MINUTES, todayLimitMinutes + bonusMinutes)
          : 0,
      },
      apps: appLimitRings,
    },
    timeline,
    ...(includeSocial ? {} : { timelineWithheld: true as const }),
    summary,
  };
}
