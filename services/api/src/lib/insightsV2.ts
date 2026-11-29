import { prisma } from "../db.js";
import { hostOf, isExcludedSiteHost } from "./siteNames.js";
import { dayKey, usageSeries, utcDay, type UsageDay } from "./usageModel.js";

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

function limitForIsoDay(dayIso: string, weekdayLimit: number, weekendLimit: number): number {
  const parsed = new Date(`${dayIso}T00:00:00Z`);
  if (Number.isNaN(parsed.getTime())) return weekdayLimit;
  const dow = parsed.getUTCDay();
  return dow === 0 || dow === 6 ? weekendLimit : weekdayLimit;
}

/**
 * Build the complete Insights v2 payload for one child over the trailing `days` window.
 *
 * Preserves the exact privacy & authorization invariants of `/v1/reports/*`:
 * - When `siteNames` is false or `includeSocial` is false, `webVisit.findMany` is never called
 *   and zero hostnames appear in `timeline` or `summary.topBlockedDomains`.
 * - When `includeSocial` is false, social/call/sms/url events are stripped from `timeline` and
 *   `summary.topBlockedDomains` is omitted (matching `GET /v1/reports/summary`).
 * - Reconciles durable `AppUsageDaily` rollups with `ActivityEvent` using `Math.max` so batches
 *   that wrote both tables are never double-counted.
 */
export async function buildChildInsights(
  childId: string,
  days: number,
  options: { siteNames?: boolean; includeSocial?: boolean; now?: Date } = {},
): Promise<ChildInsightsV2> {
  const now = options.now ?? new Date();
  const today = utcDay(now);
  const todayKey = dayKey(today);
  const since = new Date(now.getTime() - days * MS_PER_DAY);
  const siteNames = options.siteNames === true;
  const includeSocial = options.includeSocial !== false;
  const readWeb = siteNames && includeSocial;

  const [rawEvents, series, deviceApps, ruleSet, webRows, socialRows] = await Promise.all([
    prisma.activityEvent.findMany({ where: { childId, ts: { gte: since } } }),
    usageSeries(childId, days, now),
    prisma.deviceApp.findMany({ where: { device: { childId } }, select: { packageId: true, label: true } }),
    prisma.ruleSet.findUnique({ where: { childId } }),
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
          where: { childId, createdAt: { gte: since } },
          select: { id: true, app: true, severity: true, createdAt: true },
          orderBy: { createdAt: "desc" },
          take: 100,
        })
      : Promise.resolve([]),
  ]);

  const events = (rawEvents ?? []) as Array<{ id?: string; ts: Date | string; type: string; payload: unknown }>;
  const appRules = parseAppRules(ruleSet?.appRules);

  // Build packageId <-> displayName lookup from DeviceApp and RuleSet.appRules.
  const labelByPackage = new Map<string, string>();
  const packageByLowerLabel = new Map<string, string>();
  for (const row of (deviceApps ?? []) as Array<{ packageId?: string; label?: string }>) {
    const pkg = typeof row?.packageId === "string" ? row.packageId.trim() : "";
    const lbl = typeof row?.label === "string" ? row.label.trim() : "";
    if (pkg && lbl) {
      labelByPackage.set(pkg, lbl);
      if (!packageByLowerLabel.has(lbl.toLowerCase())) {
        packageByLowerLabel.set(lbl.toLowerCase(), pkg);
      }
    }
  }
  for (const rule of appRules) {
    if (rule.packageId && rule.appName && rule.appName !== rule.packageId) {
      if (!labelByPackage.has(rule.packageId)) labelByPackage.set(rule.packageId, rule.appName);
      if (!packageByLowerLabel.has(rule.appName.toLowerCase())) {
        packageByLowerLabel.set(rule.appName.toLowerCase(), rule.packageId);
      }
    }
  }

  const resolveApp = (raw: string): { key: string; packageId: string; name: string } => {
    const trimmed = raw.trim() || "unknown";
    if (labelByPackage.has(trimmed)) {
      const name = labelByPackage.get(trimmed)!;
      return { key: name.toLowerCase(), packageId: trimmed, name };
    }
    const knownPkg = packageByLowerLabel.get(trimmed.toLowerCase());
    if (knownPkg) {
      const name = labelByPackage.get(knownPkg) ?? trimmed;
      return { key: name.toLowerCase(), packageId: knownPkg, name };
    }
    return { key: trimmed.toLowerCase(), packageId: trimmed, name: trimmed };
  };

  // Track app metadata and reconciled window + today minutes.
  const appMeta = new Map<string, { packageId: string; name: string }>();
  const ensureMeta = (raw: string): string => {
    const resolved = resolveApp(raw);
    const existing = appMeta.get(resolved.key);
    if (!existing) {
      appMeta.set(resolved.key, { packageId: resolved.packageId, name: resolved.name });
    } else if (existing.packageId === existing.name && resolved.packageId !== resolved.name) {
      appMeta.set(resolved.key, { packageId: resolved.packageId, name: resolved.name });
    }
    return resolved.key;
  };

  // Rollup window + today minutes from AppUsageDaily series.
  const rollupWindowApps = new Map<string, number>();
  const rollupTodayApps = new Map<string, number>();
  const rollupByDay = new Map<string, number>();
  let rollupTotal = 0;

  for (const day of series as UsageDay[]) {
    rollupTotal += day.minutes;
    rollupByDay.set(day.day, day.minutes);
    const isToday = day.day === todayKey;
    for (const entry of day.apps) {
      const key = ensureMeta(entry.app);
      rollupWindowApps.set(key, (rollupWindowApps.get(key) ?? 0) + entry.minutes);
      if (isToday) {
        rollupTodayApps.set(key, (rollupTodayApps.get(key) ?? 0) + entry.minutes);
      }
    }
  }

  // Event window + today + per-day minutes + summary counters + timeline items.
  const eventWindowApps = new Map<string, number>();
  const eventTodayApps = new Map<string, number>();
  const eventByDay = new Map<string, number>();
  let eventTotalMinutes = 0;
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
    const dKey = dayKey(utcDay(tsDate));
    const payload = asRecord(event.payload);
    const id = typeof event.id === "string" && event.id ? event.id : `evt-${idx}`;

    if (event.type === "app_usage") {
      if (payload.live === true) continue;
      const minutes = typeof payload.minutes === "number" && Number.isFinite(payload.minutes) ? Math.max(0, Math.round(payload.minutes)) : 0;
      const rawApp = typeof payload.app === "string" && payload.app.trim() ? payload.app.trim() : "unknown";
      const key = ensureMeta(rawApp);
      const meta = appMeta.get(key)!;
      if (minutes > 0) {
        eventTotalMinutes += minutes;
        eventWindowApps.set(key, (eventWindowApps.get(key) ?? 0) + minutes);
        eventByDay.set(dKey, (eventByDay.get(dKey) ?? 0) + minutes);
        if (dKey === todayKey) {
          eventTodayApps.set(key, (eventTodayApps.get(key) ?? 0) + minutes);
        }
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
  const socialList = includeSocial
    ? ((socialRows ?? []) as Array<{ id?: string; app?: string; severity?: string; createdAt?: Date | string }>)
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

  // Reconcile per-app totals across the window and today.
  const allKeys = new Set<string>([...rollupWindowApps.keys(), ...eventWindowApps.keys()]);
  const apps: InsightsAppEntry[] = [];
  for (const key of allKeys) {
    const minutes = Math.max(rollupWindowApps.get(key) ?? 0, eventWindowApps.get(key) ?? 0);
    if (minutes <= 0) continue;
    const todayMinutes = Math.max(rollupTodayApps.get(key) ?? 0, eventTodayApps.get(key) ?? 0);
    const meta = appMeta.get(key)!;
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
  apps.sort((a, b) => (b.minutes !== a.minutes ? b.minutes - a.minutes : a.name.localeCompare(b.name)));

  const mergedPerAppSum = apps.reduce((sum, a) => sum + a.minutes, 0);
  const totalAppMinutes = Math.max(rollupTotal, eventTotalMinutes, mergedPerAppSum);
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

  // Build daily trend series (oldest first) with weekday/weekend limits.
  const weekdayLimit = ruleSet?.dailyLimitMinutes ?? DEFAULT_DAILY_LIMIT_MINUTES;
  const weekendLimit = ruleSet?.weekendLimitMinutes ?? DEFAULT_WEEKEND_LIMIT_MINUTES;
  const bonusMinutes = Math.max(0, ruleSet?.bonusMinutesToday ?? 0);

  const trend: InsightsTrendPoint[] = (series as UsageDay[]).map((d) => ({
    day: d.day,
    minutes: Math.max(rollupByDay.get(d.day) ?? 0, eventByDay.get(d.day) ?? 0),
    limitMinutes: limitForIsoDay(d.day, weekdayLimit, weekendLimit),
  }));

  // Daily + per-app limit rings (today's reconciled usage vs configured limits).
  const todayTrendMinutes = trend.length > 0 ? trend[trend.length - 1].minutes : 0;
  const todayPerAppSum = [...new Set([...rollupTodayApps.keys(), ...eventTodayApps.keys()])].reduce(
    (sum, k) => sum + Math.max(rollupTodayApps.get(k) ?? 0, eventTodayApps.get(k) ?? 0),
    0,
  );
  const todayUsedMinutes = Math.max(todayTrendMinutes, todayPerAppSum);
  const todayLimitMinutes = limitForIsoDay(todayKey, weekdayLimit, weekendLimit);

  const appLimitRings: InsightsAppLimitRing[] = [...limitByKey.values()]
    .map(({ rule, key }) => {
      const meta = appMeta.get(key) ?? { packageId: rule.packageId, name: rule.appName };
      const usedMinutes = Math.max(rollupTodayApps.get(key) ?? 0, eventTodayApps.get(key) ?? 0);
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
      return a.name.localeCompare(b.name);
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
        effectiveLimitMinutes: todayLimitMinutes > 0 ? todayLimitMinutes + bonusMinutes : 0,
      },
      apps: appLimitRings,
    },
    timeline,
    summary,
  };
}
