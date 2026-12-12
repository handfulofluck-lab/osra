import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import type { AlertBodyKey, AlertBodyParams, BlocklistPack, HelplineEntry } from "@familyshield/shared-types";

const packPath = fileURLToPath(new URL("../../data/blocklists/pack.json", import.meta.url));

let cachedHelplinesById: ReadonlyMap<string, HelplineEntry> | null = null;

function loadHelplinesById(): ReadonlyMap<string, HelplineEntry> {
  if (cachedHelplinesById) return cachedHelplinesById;
  const pack = JSON.parse(readFileSync(packPath, "utf8")) as BlocklistPack;
  const map = new Map<string, HelplineEntry>();
  for (const entry of pack.helplines ?? []) {
    const id = entry.id.trim().toLowerCase();
    if (id) map.set(id, entry);
  }
  cachedHelplinesById = map;
  return map;
}

/** Look up a helpline entry from `pack.json` by its normalized slug id. */
export function lookupHelplineById(rawId: unknown): HelplineEntry | null {
  if (typeof rawId !== "string") return null;
  const id = rawId.trim().toLowerCase();
  if (!id) return null;
  return loadHelplinesById().get(id) ?? null;
}

export interface ResolvedHelplineAlert {
  metadata: Record<string, unknown>;
  title: string;
  body: string;
  bodyKey: AlertBodyKey;
  params: AlertBodyParams;
  dedupeKey: string;
}

/**
 * #1811: Server-authoritative helpline visit alert resolver.
 *
 * Never trusts client-supplied service names, URLs, or page paths: looks up
 * `metadata.serviceId` against `pack.json`'s `helplines[]`, overwrites
 * `serviceName` and `topic` from the trusted pack entry, strips all other
 * client fields, and falls back fail-closed to `alertBodyHelplineVisitNoName`
 * when the ID is unknown or missing.
 */
export function resolveHelplineAlert(
  metadata: Record<string, unknown> | undefined,
  now: Date = new Date(),
): ResolvedHelplineAlert {
  const day = now.toISOString().slice(0, 10);
  const entry = lookupHelplineById(metadata?.serviceId);
  if (entry) {
    return {
      metadata: {
        serviceId: entry.id,
        serviceName: entry.name,
        topic: entry.topic,
      },
      title: "Help or crisis service visited",
      body: `Visited ${entry.name}. Help and crisis services are never blocked.`,
      bodyKey: "alertBodyHelplineVisit",
      params: { service: entry.name },
      dedupeKey: `helpline:${entry.id}:${day}`,
    };
  }
  return {
    metadata: {},
    title: "Help or crisis service visited",
    body: "A help or crisis service was visited. Help and crisis services are never blocked.",
    bodyKey: "alertBodyHelplineVisitNoName",
    params: {},
    dedupeKey: `helpline:unknown:${day}`,
  };
}
