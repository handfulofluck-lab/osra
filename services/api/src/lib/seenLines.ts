import { z } from "zod";
import { prisma } from "../db.js";
import { MAX_GROUPED_SOURCE_EVENT_IDS } from "./socialAlertWindow.js";

/**
 * ADR-0088 (#1139): the ten-minute summary skips the flagged lines a parent really had on the screen.
 *
 * What a parent saw is that parent's own. It is used for the summary only, never returned by a route or sent to
 * another parent, and it is not a review: "Mark as reviewed" stays a separate, family-wide act. Whenever the
 * server can't tell, the parent is notified.
 */

/**
 * Off unless a server says `true`: the legal texts a family agreed to must name the two records first (legal pack,
 * version 4). While off, nothing is written about a parent and everybody gets every summary. Summaries that were
 * skipped before it was turned off stay skipped (`withoutSkippedSummaries`), or old ones would be announced late.
 */
export function summarySkipsSeenLines(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.SUMMARY_SKIPS_SEEN_LINES_ENABLED === "true";
}

/** Only alerts of the last day can still send a summary, so older marks have no use (`applyRetention`). */
export const SEEN_LINES_RETENTION_MS = 2 * 24 * 60 * 60_000;

export const SeenLinesSchema = z.object({
  eventIds: z.array(z.string().min(1).max(100)).min(1).max(MAX_GROUPED_SOURCE_EVENT_IDS),
}).strict();

type Metadata = Record<string, unknown>;

const metadataOf = (value: unknown): Metadata =>
  value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Metadata) : {};

const lineIds = (metadata: unknown): string[] => {
  const ids = metadataOf(metadata).sourceEventIds;
  return Array.isArray(ids) ? ids.filter((id): id is string => typeof id === "string" && id.length > 0) : [];
};

/** Store the lines of this alert that this parent had on the screen. Ids that are not the alert's own are ignored. */
export async function recordSeenLines(
  parentId: string,
  alert: { childId: string | null; metadata: unknown },
  eventIds: readonly string[],
): Promise<void> {
  if (!summarySkipsSeenLines() || !alert.childId) return;
  const own = new Set(lineIds(alert.metadata));
  const wanted = [...new Set(eventIds)].filter((id) => own.has(id));
  if (wanted.length === 0) return;
  const events = await prisma.socialEvent.findMany({
    where: { id: { in: wanted }, childId: alert.childId },
    select: { id: true },
  });
  if (events.length === 0) return;
  await prisma.socialLineSeen.createMany({
    data: events.map(({ id }) => ({ parentId, socialEventId: id })),
    skipDuplicates: true,
  });
}

/**
 * The lines of one alert that the next summary is about, oldest first, or null when they can't be named for certain.
 * The list of ids follows the order of the count only while it holds every line: a line without an id, or an alert with
 * more lines than the list keeps, makes the positions meaningless.
 */
export function pendingLineIds(metadata: unknown, flaggedCount: number, coveredCount: number): string[] | null {
  const ids = lineIds(metadata);
  return ids.length === flaggedCount ? ids.slice(coveredCount) : null;
}

/** The parents who saw every one of these lines. */
export async function parentsWhoSawAll(eventIds: readonly string[]): Promise<string[]> {
  if (eventIds.length === 0) return [];
  const rows = await prisma.socialLineSeen.findMany({
    where: { socialEventId: { in: [...eventIds] } },
    select: { parentId: true, socialEventId: true },
  });
  const seen = new Map<string, Set<string>>();
  for (const { parentId, socialEventId } of rows ?? []) {
    let lines = seen.get(parentId);
    if (!lines) seen.set(parentId, (lines = new Set()));
    lines.add(socialEventId);
  }
  return [...seen].filter(([, lines]) => eventIds.every((id) => lines.has(id))).map(([parentId]) => parentId);
}

/**
 * Leaves out, for this parent, every summary that was not sent to them. The app announces each delivery it finds in
 * this list and has not shown yet, so without this a later wake for another alert would announce the skipped one.
 */
export async function withoutSkippedSummaries<T extends { id: string; acknowledged: boolean; metadata: unknown }>(
  parentId: string,
  alerts: T[],
): Promise<T[]> {
  const candidates = alerts.filter((a) => !a.acknowledged && metadataOf(a.metadata).summaryPushed === true);
  if (candidates.length === 0) return alerts;
  const rows = await prisma.alertSummarySkip.findMany({
    where: { parentId, alertId: { in: candidates.map((a) => a.id) } },
    select: { deliveryId: true },
  });
  if (!rows || rows.length === 0) return alerts;
  const skipped = new Set<unknown>(rows.map((row) => row.deliveryId));
  return alerts.map((alert) => {
    const metadata = metadataOf(alert.metadata);
    const history = metadata.pushDeliveries;
    const latestSkipped = skipped.has(metadata.pushDeliveryId);
    const kept = Array.isArray(history) ? history.filter((d) => !skipped.has(metadataOf(d).id)) : history;
    if (!latestSkipped && (!Array.isArray(history) || (kept as unknown[]).length === history.length)) return alert;
    const { pushDeliveryId, ...rest } = metadata;
    return {
      ...alert,
      metadata: { ...rest, ...(latestSkipped ? {} : { pushDeliveryId }), ...(kept === undefined ? {} : { pushDeliveries: kept }) },
    };
  });
}
