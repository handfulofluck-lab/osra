import { withoutAlertLocation } from "./alertLocation.js";
import { stripBlockedSiteAlert, SUGGESTIVE_SITE_CATEGORY } from "./siteNames.js";

/**
 * Removes site names from a `web_threat` or `suggestive_site` alert row or realtime event when a
 * guardian holds `alerts` without `social` (ADR-0014: site names are browsing content, matching
 * `/v1/reports/web`, `/v1/reports/activity`, and `/v1/reports/summary`).
 *
 * The alert itself stays with its general title and body; every site-name copy leaves
 * (`metadata.domain`/`host`/`hostname`/`site`/`url`, `metadata.reason` host suffix,
 * `metadata.bodyParams` site keys, `metadata.blockGroup.attempts[].site`, and host-bearing or
 * domain-hashed `dedupeKey`). When a stored site name was actually removed for this reader (and
 * `metadata.siteNameDeleted` is not already set), sets `metadata.siteNameWithheld: true` so the
 * Parent app can show the permission notice instead of the "not collected" notice; never sets
 * `metadata.siteNameDeleted` and leaves alerts that never carried a site name unmarked.
 *
 * Returns the original object untouched when there is nothing to remove.
 */
export function withoutAlertSiteNames<T>(alert: T): T {
  if (typeof alert !== "object" || alert === null) return alert;
  const row = alert as Record<string, unknown>;
  const category = row.category;
  if (category !== "web_threat" && category !== SUGGESTIVE_SITE_CATEGORY) return alert;

  const stripped = stripBlockedSiteAlert(
    {
      metadata: row.metadata,
      dedupeKey: typeof row.dedupeKey === "string" || row.dedupeKey === null ? row.dedupeKey : undefined,
      title: typeof row.title === "string" ? row.title : undefined,
      body: typeof row.body === "string" ? row.body : undefined,
    },
    { marker: "withheld", replaceCopy: category === "web_threat" },
  );
  if (!stripped) return alert;
  return { ...row, ...stripped } as T;
}

/**
 * Single alert redaction helper for family readers (list, review/ack answers, and live events).
 *
 * `permissions === null` means an owner, co-parent, or non-guardian caller whose rows stay intact.
 * For a guardian, location keys require `location` and site names require `social`.
 */
export function redactAlertForPermissions<T>(alert: T, permissions: readonly string[] | null): T {
  if (permissions === null) return alert;
  let current = alert;
  if (!permissions.includes("location")) current = withoutAlertLocation(current);
  if (!permissions.includes("social")) current = withoutAlertSiteNames(current);
  return current;
}
