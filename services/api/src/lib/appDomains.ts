import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

/**
 * #1439: server-side parity table matching Android `AppDomainBlockPolicy.appDomains`.
 *
 * When a parent blocks an app on the child's phone, the child's DNS filter automatically blocks
 * the websites that serve that app without writing them into `RuleSet.blockedDomains`. Those
 * blocked DNS hits are still recorded in `ActivityEvent` / `WebVisit`. Once the parent unblocks
 * the app, the parent's blocked-site list must immediately stop showing those auto-blocked sites
 * while NEVER removing sites the parent added manually to `RuleSet.blockedDomains`, sites still
 * owned by another blocked app (e.g. `messenger.com` while Facebook remains blocked), or sites
 * still blocked by an active blocked category (e.g. `reddit.com` / `x.com` under
 * `social_media_nsfw`).
 */
export const APP_BLOCKED_DOMAINS: Readonly<Record<string, readonly string[]>> = {
  "com.google.android.youtube": ["youtube.com", "youtu.be", "youtube-nocookie.com"],
  "com.google.android.apps.youtube.music": ["youtube.com", "youtu.be"],
  "com.google.android.apps.youtube.kids": ["youtube.com", "youtu.be", "youtubekids.com"],
  "com.instagram.android": ["instagram.com", "instagr.am", "cdninstagram.com"],
  "com.zhiliaoapp.musically": ["tiktok.com", "tiktokv.com", "musically.com"],
  "com.ss.android.ugc.trill": ["tiktok.com", "tiktokv.com", "musically.com"],
  "com.facebook.katana": ["facebook.com", "fb.com", "messenger.com"],
  "com.facebook.orca": ["messenger.com", "facebook.com", "fb.com"],
  "com.snapchat.android": ["snapchat.com", "sc-cdn.net"],
  "com.twitter.android": ["x.com", "twitter.com", "t.co"],
  "com.x.android": ["x.com", "twitter.com", "t.co"],
  "com.reddit.frontpage": ["reddit.com", "redd.it", "redditmedia.com"],
  "com.discord": ["discord.com", "discord.gg", "discordapp.com", "discordapp.net"],
  "com.whatsapp": ["whatsapp.com", "whatsapp.net"],
  "com.whatsapp.w4b": ["whatsapp.com", "whatsapp.net"],
  "org.telegram.messenger": ["telegram.org", "t.me", "telegram.me"],
  "com.netflix.mediaclient": ["netflix.com"],
  "com.spotify.music": ["spotify.com", "scdn.co"],
};

const ALL_APP_DOMAINS: readonly string[] = [
  ...new Set(Object.values(APP_BLOCKED_DOMAINS).flat().map((d) => d.toLowerCase())),
];

export function normalizeDomain(raw: string): string {
  return raw.trim().toLowerCase().replace(/^\*\./, "").replace(/\.+$/, "");
}

/** DNS label-suffix match: `web.telegram.org` matches `telegram.org`, `nottelegram.org` does not. */
export function domainMatches(host: string, registrable: string): boolean {
  const h = normalizeDomain(host);
  const r = normalizeDomain(registrable);
  if (!h || !r) return false;
  return h === r || h.endsWith(`.${r}`);
}

/** Returns normalized registrable domains owned by apps currently set to `action: "block"`. */
export function blockedDomainsForAppRules(appRules: unknown): Set<string> {
  const out = new Set<string>();
  if (!Array.isArray(appRules)) return out;
  for (const raw of appRules) {
    if (!raw || typeof raw !== "object") continue;
    const r = raw as { packageId?: unknown; action?: unknown };
    if (typeof r.packageId !== "string" || typeof r.action !== "string") continue;
    if (r.action.trim().toLowerCase() !== "block") continue;
    const domains = APP_BLOCKED_DOMAINS[r.packageId.trim()];
    if (!domains) continue;
    for (const d of domains) out.add(d.toLowerCase());
  }
  return out;
}

const packPath = fileURLToPath(new URL("../../data/blocklists/pack.json", import.meta.url));

let cachedCategoryDomains: Map<string, readonly string[]> | null = null;

function categoryDomainsByName(): Map<string, readonly string[]> {
  if (cachedCategoryDomains) return cachedCategoryDomains;
  const map = new Map<string, readonly string[]>();
  const raw = JSON.parse(readFileSync(packPath, "utf8")) as {
    categories?: Array<{ category?: unknown; domains?: unknown }>;
  };
  for (const entry of raw.categories ?? []) {
    if (typeof entry?.category !== "string" || !Array.isArray(entry.domains)) continue;
    const key = entry.category.trim().toLowerCase();
    if (!key) continue;
    const domains = entry.domains
      .filter((d): d is string => typeof d === "string")
      .map(normalizeDomain)
      .filter(Boolean);
    map.set(key, domains);
  }
  cachedCategoryDomains = map;
  return map;
}

/** Returns normalized registrable domains covered by the child's active `blockedCategories`. */
export function blockedDomainsForCategories(blockedCategories: unknown): Set<string> {
  const out = new Set<string>();
  if (!Array.isArray(blockedCategories) || blockedCategories.length === 0) return out;
  const byCategory = categoryDomainsByName();
  for (const raw of blockedCategories) {
    if (typeof raw !== "string") continue;
    const domains = byCategory.get(raw.trim().toLowerCase());
    if (!domains) continue;
    for (const d of domains) out.add(d);
  }
  return out;
}

export interface RuleSetBlockView {
  appRules?: unknown;
  blockedDomains?: unknown;
  blockedCategories?: unknown;
}

/**
 * Returns `true` when a blocked-site entry for `host` belongs to an app's auto-blocked domains,
 * NO currently-blocked app owns it, the parent did NOT manually add it to `blockedDomains`,
 * AND NO active `blockedCategories` entry still blocks it.
 *
 * When `ruleSet` is absent/null, returns `false` (never hides data without a current ruleset).
 */
export function isAutoBlockedAppDomainHidden(
  host: string,
  ruleSet: RuleSetBlockView | null | undefined,
): boolean {
  if (!ruleSet) return false;
  const h = normalizeDomain(host);
  if (!h) return false;
  if (!ALL_APP_DOMAINS.some((d) => domainMatches(h, d))) return false;

  const manual = Array.isArray(ruleSet.blockedDomains)
    ? ruleSet.blockedDomains.filter((v): v is string => typeof v === "string").map(normalizeDomain).filter(Boolean)
    : [];
  if (manual.some((m) => domainMatches(h, m))) return false;

  const activeCategoryDomains = blockedDomainsForCategories(ruleSet.blockedCategories);
  for (const catDomain of activeCategoryDomains) {
    if (domainMatches(h, catDomain)) return false;
  }

  const activeAppDomains = blockedDomainsForAppRules(ruleSet.appRules);
  for (const active of activeAppDomains) {
    if (domainMatches(h, active)) return false;
  }
  return true;
}

/**
 * #1439 (Codex 7365273013 + Ahmed 7370036318): returns the exact DB-predicate parts for `blockedOnly`
 * web history:
 * - `hiddenAppDomains`: every canonical app domain currently NOT covered by an active blocked app,
 *   NOT equal to / a subdomain of a manual `blockedDomains` entry, and NOT covered by an active
 *   `blockedCategories` entry.
 * - `manualExceptions`: every manual `blockedDomains` entry or active category domain that sits
 *   beneath one of `hiddenAppDomains` (e.g. `special.telegram.org` while `telegram.org` is hidden).
 *
 * A row is visible iff `(NOT matching any hiddenAppDomains) OR (matching any manualExceptions)`.
 */
export function blockedHistoryDomainFilter(
  ruleSet: RuleSetBlockView | null | undefined,
): { hiddenAppDomains: string[]; manualExceptions: string[] } {
  if (!ruleSet) return { hiddenAppDomains: [], manualExceptions: [] };
  const manual = Array.isArray(ruleSet.blockedDomains)
    ? ruleSet.blockedDomains.filter((v): v is string => typeof v === "string").map(normalizeDomain).filter(Boolean)
    : [];
  const categoryDomains = [...blockedDomainsForCategories(ruleSet.blockedCategories)];
  const hiddenAppDomains = ALL_APP_DOMAINS.filter((d) => isAutoBlockedAppDomainHidden(d, ruleSet));
  const exceptionPool = [...new Set([...manual, ...categoryDomains])];
  const manualExceptions = exceptionPool.filter((m) => hiddenAppDomains.some((d) => domainMatches(m, d)));
  return { hiddenAppDomains, manualExceptions };
}
