/**
 * #830 gating for site names (Fable B1, Claude's conditions): the server flag, the host exclusions and
 * the shorter retention window live here so one file answers "may a name reach a family".
 */

/**
 * Off unless `SITE_NAMES_ENABLED=true`. Karim's condition (16 Nov): the privacy notice (#649) names the
 * collection and Play's Data safety form declares web browsing history before any family sees a name.
 * While it is off the API stores no visit for a name that was not blocked, whatever a phone sends; the
 * agent also learns this flag and sends nothing (see `RuleSetDto.siteNames`).
 */
export function siteNamesEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return String(env.SITE_NAMES_ENABLED ?? "").trim().toLowerCase() === "true";
}

/**
 * Off unless `BLOCKED_SITE_NAMES_ENABLED=true` (or `SITE_NAMES_ENABLED=true`).
 * Turns on domain-only reporting for **blocked** sites without collecting visited (unblocked) sites.
 * Kept separate from `SITE_NAMES_ENABLED` (and projected as its own `RuleSet.blockedSiteNames` field)
 * so an older app that only understands `siteNames` stays off for visits.
 */
export function blockedSiteNamesEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return siteNamesEnabled(env) || String(env.BLOCKED_SITE_NAMES_ENABLED ?? "").trim().toLowerCase() === "true";
}

/**
 * The server's own words for a blocked site. The filter sees that the device asked for the address, never
 * whether a person opened the page: an app or an advert can ask for it alone.
 */
export const GENERIC_WEB_THREAT_TITLE = "Blocked site";
export const GENERIC_WEB_THREAT_BODY =
  "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.";

export const SUGGESTIVE_SITE_CATEGORY = "suggestive_site";

/** A second default-off gate for collecting names for suggestive-site alerts (#1817). */
export function suggestiveSiteAlertsEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return siteNamesEnabled(env) && env.SUGGESTIVE_SITE_ALERTS_ENABLED === "true";
}

/**
 * One list, because three different owners would drift: our own API, the search-enforcement hosts the
 * DNS filter forces (they are the filter talking to itself), and the names Android and the OS resolve
 * to decide whether the phone is online. A report that showed these would say "sites your child
 * visited" about lookups the child never made.
 */
export const EXCLUDED_SITE_HOSTS: readonly string[] = [
  "osratech.com",
  "api.osratech.com",
  "staging.osratech.com",
  "forcesafesearch.google.com",
  "strict.bing.com",
  "safe.duckduckgo.com",
  "restrict.youtube.com",
  "restrictmoderate.youtube.com",
  "connectivitycheck.gstatic.com",
  "connectivitycheck.android.com",
  "clients3.google.com",
  "time.android.com",
  "time.google.com",
  "android.clients.google.com",
];

/** Exact match for every listed host, plus any subdomain of our own domain. */
export function isExcludedSiteHost(host: string): boolean {
  const h = host.trim().replace(/\.+$/, "").toLowerCase().replace(/^\*?\./, "");
  if (!h) return true;
  if (EXCLUDED_SITE_HOSTS.includes(h)) return true;
  return h === "osratech.com" || h.endsWith(".osratech.com");
}

/** The host name of a URL or bare host; empty when the value has none. */
export function hostOf(value: string): string {
  const trimmed = value.trim().replace(/^\*?\./, "").replace(/\.$/, "");
  if (!trimmed) return "";
  try {
    const withScheme = /^[a-z][a-z0-9+.-]*:\/\//i.test(trimmed) ? trimmed : `https://${trimmed}`;
    // A DNS name can arrive with its trailing dot; the stored host never carries it.
    return new URL(withScheme).hostname.toLowerCase().replace(/\.+$/, "");
  } catch {
    return "";
  }
}

/**
 * Claude's ruling on #841 finding 5: while the flag is off, a blocked attempt still reaches the parent as
 * a count, with **no host**. This strips the host from a `web_threat` alert's metadata and replaces the
 * per-host dedupe key with a per-day one, so repeats still group but nothing names a site.
 */
export function redactBlockedSiteHost(
  metadata: Record<string, unknown> | undefined,
  at: Date = new Date(),
): Record<string, unknown> {
  // An allowlist, not "drop domain": a client that sends `host`, `url` or `site` must not have it stored
  // either (Fable's blocker B). Only the coarse reason and the day survive.
  const reason = typeof metadata?.reason === "string" ? metadata.reason.split(":")[0] : "";
  return {
    ...(reason ? { reason } : {}),
    day: at.toISOString().slice(0, 10),
  };
}

/** The hostless dedupe key for a blocked attempt while the flag is off: one row per day. */
export function redactedBlockedSiteKey(at: Date = new Date()): string {
  return `web:${at.toISOString().slice(0, 10)}`;
}

export const LEGACY_WEB_THREAT_TITLE = "Blocked site opened";
export const LEGACY_WEB_THREAT_BODY = "Your child tried to open a blocked site.";
export const ACCESS_REQUEST_WEB_THREAT_TITLE = "Access requested";
export const ACCESS_REQUEST_WEB_THREAT_BODY = "Your child asked to open a blocked site.";

const SAFE_WEB_THREAT_TITLES = new Set([
  GENERIC_WEB_THREAT_TITLE,
  LEGACY_WEB_THREAT_TITLE,
  ACCESS_REQUEST_WEB_THREAT_TITLE,
]);
const SAFE_WEB_THREAT_BODIES = new Set([
  GENERIC_WEB_THREAT_BODY,
  LEGACY_WEB_THREAT_BODY,
  ACCESS_REQUEST_WEB_THREAT_BODY,
]);
const SITE_METADATA_KEYS = ["domain", "host", "hostname", "url", "site"] as const;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const DOMAIN_IN_TEXT_RE =
  /(?:https?:\/\/|(?:^|[\s:(\[@"'`])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}(?=$|[\s:/?#,;)\]"'`]))/i;
const NAMED_DEDUPE_KEY_RE =
  /^(?:(?:held\|)?web:([^:]+):\d{4}-\d{2}-\d{2}|grp:web:([^:]+):\d{4}-\d{2}-\d{2}:\d+|request:[^:]+:web:([^:]+):(?:[0-9a-f-]{36}:|time:\d+))$/i;

function dedupeKeyHasSiteName(key: string): boolean {
  const m = NAMED_DEDUPE_KEY_RE.exec(key);
  if (m && (m[1] || m[2] || m[3])) return true;
  return DOMAIN_IN_TEXT_RE.test(key);
}

/**
 * Allowlists and reduces a `web_threat` alert's metadata to its bare domain (no path, query, scheme or
 * port) when blocked-site names are enabled. Returns `null` when no usable non-excluded host exists so
 * the caller falls back to `redactBlockedSiteHost`.
 */
export function sanitizeBlockedSiteMetadata(
  metadata: Record<string, unknown> | undefined,
): Record<string, unknown> | null {
  if (!metadata) return null;
  let raw = "";
  for (const key of SITE_METADATA_KEYS) {
    const value = metadata[key];
    if (typeof value === "string" && value.trim()) {
      raw = value;
      break;
    }
  }
  const host = hostOf(raw).slice(0, 253);
  if (!host || isExcludedSiteHost(host)) return null;

  const out: Record<string, unknown> = { domain: host };
  if (typeof metadata.reason === "string" && metadata.reason.trim()) {
    const trimmed = metadata.reason.trim();
    const colon = trimmed.indexOf(":");
    if (colon === -1) {
      out.reason = trimmed.slice(0, 64);
    } else {
      const prefix = trimmed.slice(0, colon).trim().slice(0, 32);
      const rest = trimmed.slice(colon + 1).trim();
      const urlLike = prefix === "blocked_domain" || /[:/?#]/.test(rest);
      const cleanRest = urlLike ? hostOf(rest).slice(0, 253) : rest.slice(0, 64);
      if (prefix && cleanRest) out.reason = `${prefix}:${cleanRest}`;
      else if (prefix) out.reason = prefix;
    }
  }
  if (typeof metadata.category === "string" && metadata.category.trim()) {
    out.category = metadata.category.trim().slice(0, 64);
  }
  if (metadata.requestType === "access" || metadata.requestType === "time") {
    out.requestType = metadata.requestType;
  }
  if (typeof metadata.requestId === "string" && UUID_RE.test(metadata.requestId.trim())) {
    out.requestId = metadata.requestId.trim().toLowerCase();
  }
  if (typeof metadata.day === "string" && DAY_RE.test(metadata.day.trim())) {
    out.day = metadata.day.trim();
  }
  return out;
}

/** True when a `web_threat` dedupe key already carries no site name. */
export function isHostlessBlockedSiteKey(key: string): boolean {
  return (
    /^web:\d{4}-\d{2}-\d{2}$/.test(key) ||
    /^held\|web:\d{4}-\d{2}-\d{2}$/.test(key) ||
    /^grp:web::\d{4}-\d{2}-\d{2}:\d+$/.test(key) ||
    /^request:[^:]+:web::(?:[0-9a-f-]{36}:|time:\d+)$/i.test(key)
  );
}

export interface StrippedBlockedSiteAlert {
  metadata?: Record<string, unknown>;
  dedupeKey?: null;
  title?: string;
  body?: string;
}

/**
 * Strips every copy of a blocked site's domain from a `web_threat` alert once it passes the 90-day
 * site-name retention window, while keeping the hostless alert record for the 12-month alert window.
 * Sets `metadata.siteNameDeleted = true` only when a stored site name was actually removed (#2258).
 * Returns `null` when the row already carries no site name (idempotent).
 */
export function stripBlockedSiteAlert(
  alert: {
    metadata?: unknown;
    dedupeKey?: string | null;
    title?: string;
    body?: string;
  },
  options: { marker?: "deleted" | "withheld" | "none"; replaceCopy?: boolean } = {},
): StrippedBlockedSiteAlert | null {
  const marker = options.marker ?? "deleted";
  const replaceCopy = options.replaceCopy ?? true;
  let changed = false;
  let removedSiteName = false;
  const update: StrippedBlockedSiteAlert = {};
  const existingMeta =
    alert.metadata && typeof alert.metadata === "object" && !Array.isArray(alert.metadata)
      ? (alert.metadata as Record<string, unknown>)
      : null;

  if (existingMeta) {
    let metaChanged = false;
    const nextMeta: Record<string, unknown> = { ...existingMeta };

    for (const key of SITE_METADATA_KEYS) {
      if (key in nextMeta) {
        const val = nextMeta[key];
        if (typeof val === "string" && val.trim().length > 0) removedSiteName = true;
        delete nextMeta[key];
        metaChanged = true;
      }
    }

    if (typeof nextMeta.reason === "string" && nextMeta.reason.includes(":")) {
      const colon = nextMeta.reason.indexOf(":");
      const prefix = nextMeta.reason.slice(0, colon).trim();
      const rest = nextMeta.reason.slice(colon + 1).trim();
      if (rest.length > 0) removedSiteName = true;
      if (prefix) nextMeta.reason = prefix;
      else delete nextMeta.reason;
      metaChanged = true;
    }

    const bodyParams = nextMeta.bodyParams;
    if (bodyParams && typeof bodyParams === "object" && !Array.isArray(bodyParams)) {
      const params = bodyParams as Record<string, unknown>;
      if (SITE_METADATA_KEYS.some((k) => k in params)) {
        const cleanedParams = { ...params };
        for (const key of SITE_METADATA_KEYS) {
          const val = cleanedParams[key];
          if (typeof val === "string" && val.trim().length > 0) removedSiteName = true;
          delete cleanedParams[key];
        }
        nextMeta.bodyParams = cleanedParams;
        metaChanged = true;
      }
    }

    const blockGroup = nextMeta.blockGroup;
    if (blockGroup && typeof blockGroup === "object" && !Array.isArray(blockGroup)) {
      const group = blockGroup as Record<string, unknown>;
      if (Array.isArray(group.attempts)) {
        let attemptsChanged = false;
        const cleanedAttempts = group.attempts.map((entry) => {
          if (entry && typeof entry === "object" && !Array.isArray(entry) && "site" in entry) {
            const rawSite = (entry as Record<string, unknown>).site;
            if (typeof rawSite === "string" && rawSite.trim().length > 0) removedSiteName = true;
            attemptsChanged = true;
            const copy = { ...(entry as Record<string, unknown>) };
            delete copy.site;
            return copy;
          }
          return entry;
        });
        if (attemptsChanged) {
          nextMeta.blockGroup = { ...group, attempts: cleanedAttempts };
          metaChanged = true;
        }
      }
    }

    if (metaChanged) {
      update.metadata = nextMeta;
      changed = true;
    }
  }

  if (typeof alert.dedupeKey === "string" && !isHostlessBlockedSiteKey(alert.dedupeKey)) {
    if (dedupeKeyHasSiteName(alert.dedupeKey)) removedSiteName = true;
    update.dedupeKey = null;
    changed = true;
  }

  if (replaceCopy && typeof alert.title === "string" && !SAFE_WEB_THREAT_TITLES.has(alert.title)) {
    if (DOMAIN_IN_TEXT_RE.test(alert.title)) removedSiteName = true;
    update.title = GENERIC_WEB_THREAT_TITLE;
    changed = true;
  }

  if (replaceCopy && typeof alert.body === "string" && !SAFE_WEB_THREAT_BODIES.has(alert.body)) {
    if (DOMAIN_IN_TEXT_RE.test(alert.body)) removedSiteName = true;
    update.body = GENERIC_WEB_THREAT_BODY;
    changed = true;
  }

  if (!changed) return null;

  if (removedSiteName && marker === "deleted") {
    update.metadata = { ...(update.metadata ?? existingMeta ?? {}), siteNameDeleted: true };
  } else if (removedSiteName && marker === "withheld") {
    const baseMeta = update.metadata ?? existingMeta ?? {};
    if (baseMeta.siteNameDeleted !== true) {
      update.metadata = { ...baseMeta, siteNameWithheld: true };
    }
  }
  return update;
}

/**
 * Site names are kept for 90 days, and never longer than the other raw rows. The privacy notice and the
 * store form name that period, so the cleanup job must not inherit a raised `RETENTION_DAYS` silently.
 */
export const SITE_VISIT_RETENTION_DAYS = 90;

export function siteVisitRetentionDays(rawRetentionDays: number): number {
  return Math.min(SITE_VISIT_RETENTION_DAYS, Math.max(1, Math.trunc(rawRetentionDays)));
}
