/**
 * osra-security#123 (Codex review of #1561): a flagged-search alert must never carry the search itself
 * outside the vault. The full search URL can contain the query (`?q=…`), and `metadata` travels with
 * the generic alert list and every realtime alert frame, i.e. to the whole `alerts` audience — wider
 * than the `alerts` + `social` pair that may read the decrypted words through `GET /v1/alerts/:id/searches`.
 *
 * Three rules, one place:
 * 1. New search alerts never store `url` (searchAlertWindow.ts stops writing it, and a grouped update
 *    drops one an older row still carries).
 * 2. Every public representation (list rows, realtime `alert` frames) strips `url` from a search alert,
 *    so rows written before this fix are covered without a migration.
 * 3. The engine name shown and stored is a known engine key, never free text from the device.
 */

/** Engine keys the child agent sends (apps/child-android), lowercase. Anything else becomes `web`. */
export const KNOWN_SEARCH_ENGINES: ReadonlySet<string> = new Set([
  "google",
  "bing",
  "youtube",
  "duckduckgo",
  "yahoo",
  "yandex",
  "ecosia",
  "brave",
  "startpage",
  "baidu",
  "google_app",
  "whatsapp",
  "instagram",
  "tiktok",
  "snapchat",
  "twitter",
  "discord",
  "line",
  "telegram",
  "reddit",
  "messenger",
  "facebook",
  "in_app",
]);

/** The stored/displayed engine: a known lowercase key, or `web` when the device sent anything else. */
export function safeSearchEngineKey(raw: string): string {
  const key = raw.trim().toLowerCase();
  return KNOWN_SEARCH_ENGINES.has(key) ? key : "web";
}

function asObject(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : null;
}

/** A search alert's metadata: written by `recordFlaggedSearchAlert` (bodyKey) or older rows with an engine. */
function isSearchMetadata(meta: Record<string, unknown>): boolean {
  return meta.bodyKey === "alertBodySearchFlagged" || typeof meta.engine === "string";
}

/** The alert with `metadata.url` removed when it is a search alert; any other alert is returned as is. */
export function withoutSearchUrl<T>(alert: T): T {
  const row = asObject(alert);
  const meta = row ? asObject(row.metadata) : null;
  if (!row || !meta || !("url" in meta) || !isSearchMetadata(meta)) return alert;
  const { url: _dropped, ...rest } = meta;
  return { ...row, metadata: rest } as T;
}

/** Realtime frames: an `alert` event's payload goes through [withoutSearchUrl]; other events pass. */
export function scrubRealtimeEvent(event: unknown): unknown {
  const frame = asObject(event);
  if (!frame || frame.type !== "alert" || !("payload" in frame)) return event;
  return { ...frame, payload: withoutSearchUrl(frame.payload) };
}
