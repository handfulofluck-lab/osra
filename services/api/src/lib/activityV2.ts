import type { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { CONSENT_PERIOD_ENDED, fromEndedPeriod, loadConsentPeriod, type ConsentPeriod } from "./consentPeriod.js";
import { recordActivityUsage } from "./usageModel.js";
import { isPaused } from "./servicePause.js";
import { isExcludedSiteHost, siteNamesEnabled } from "./siteNames.js";

/**
 * The v2 activity upload (ADR-0068, #1912): site visits and lock periods a phone kept while it was offline.
 *
 * Every event carries an ID the phone minted once. The receipt row for (device, event ID) is the only authority on
 * whether an event is new, so an upload whose answer was lost can be sent again and is stored once. v1 is unchanged.
 */

/** Off unless `ACTIVITY_V2_ENABLED=1`: the route answers 404 and the rules tell phones to keep using v1. */
export function activityV2Enabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.ACTIVITY_V2_ENABLED === "1";
}

export const ACTIVITY_V2_MAX_EVENTS = 500;
/** Both bounds are inclusive and are compared with the event's own time, which v2 never moves. */
export const ACTIVITY_V2_MAX_AGE_MS = 7 * 86_400_000;
export const ACTIVITY_V2_MAX_AHEAD_MS = 5 * 60_000;
/**
 * One day longer than an event may be old. A repeat that comes after its receipt is gone is therefore always
 * older than seven days and is refused as stale, never stored a second time (ADR-0068 §9).
 */
export const ACTIVITY_RECEIPT_RETENTION_MS = 8 * 86_400_000;
const PURGE_BATCH = 5_000;

const MAX_INT = 2_147_483_647;
const count = z.number().int().min(0).max(MAX_INT);
const countersSchema = z.object({
  seq: z.number().int().min(1).max(MAX_INT),
  droppedUrl: count,
  droppedLock: count,
  expiredUrl: count,
  expiredLock: count,
});

/**
 * What makes the whole request a 400: an ID, time or type that cannot be used, the same ID twice, or nothing to do.
 * A payload that breaks its own rules is judged per event instead, so one bad row never costs the other rows.
 */
export const activityV2Schema = z
  .object({
    events: z
      .array(
        z.object({
          // Lowercase before every comparison and before storing: the same ID in upper case is the same event.
          eventId: z.string().uuid().transform((id) => id.toLowerCase()),
          ts: z.string().datetime().refine((ts) => !Number.isNaN(Date.parse(ts)), "invalid date"),
          type: z.enum(["url", "lock_period"]),
          payload: z.record(z.unknown()),
          // The settings period the event was collected in, as the phone got it with its rules. One that isn't ours
          // costs only this event, so its length isn't checked here.
          consentPeriod: z.string().nullish(),
        }),
      )
      .max(ACTIVITY_V2_MAX_EVENTS)
      .default([]),
    counters: countersSchema.optional(),
  })
  .refine((body) => body.events.length > 0 || body.counters !== undefined, "events or counters required")
  .refine((body) => new Set(body.events.map((e) => e.eventId)).size === body.events.length, "repeated eventId");

export type ActivityV2Batch = z.infer<typeof activityV2Schema>;
type ActivityV2Event = ActivityV2Batch["events"][number];
type GapCounters = z.infer<typeof countersSchema>;

export type DiscardReason = "stale" | "future" | "site_disabled" | "excluded" | "invalid" | "service_paused" | typeof CONSENT_PERIOD_ENDED;
export type ActivityV2Result =
  | { eventId: string; outcome: "stored" | "duplicate"; storedTs: string }
  | { eventId: string; outcome: "discarded"; reason: DiscardReason }
  | { eventId: string; outcome: "retry" };

export interface ActivityV2Reply {
  accepted: number;
  results: ActivityV2Result[];
  counters?: { seq: number; outcome: "applied" | "duplicate" };
}

type Judgement =
  | { keep: true; payload: Record<string, unknown> }
  | { keep: false; reason: DiscardReason };

const HOST_LABEL = "[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?";
const HOST = new RegExp(`^${HOST_LABEL}(?:\\.${HOST_LABEL})*$`);

/**
 * The stored form of a bare host name, or null. Anything that is more than a name (a scheme, path, query, port, user
 * or space) is refused and never cut down to one: a phone that sends an address has a bug, and guessing would hide it.
 */
export function strictHost(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const host = raw.toLowerCase().replace(/\.$/, "");
  if (host.length > 253 || !HOST.test(host) || host === "unknown") return null;
  return host;
}

const urlPayload = z.object({ host: z.string(), blocked: z.boolean() }).strict();
const lockPayload = z
  .object({
    startedAt: z.string().datetime(),
    endedAt: z.string().datetime().nullable(),
    attempts: count,
    mode: z.enum(["locked", "paused_internet"]),
  })
  .strict();

/**
 * What happens to an event the server has not seen before, under the clock, the settings period and the site-name
 * setting of this moment. An event from an earlier period is refused before anything else in it is looked at.
 */
export function judgeActivityEvent(event: ActivityV2Event, now: Date, siteNames: boolean, period: ConsentPeriod | null): Judgement {
  if (fromEndedPeriod(period, { reference: event.consentPeriod, capturedAt: event.ts })) return { keep: false, reason: CONSENT_PERIOD_ENDED };
  const at = Date.parse(event.ts);
  if (at < now.getTime() - ACTIVITY_V2_MAX_AGE_MS) return { keep: false, reason: "stale" };
  if (at > now.getTime() + ACTIVITY_V2_MAX_AHEAD_MS) return { keep: false, reason: "future" };
  if (event.type === "lock_period") {
    const lock = lockPayload.safeParse(event.payload);
    return lock.success ? { keep: true, payload: lock.data } : { keep: false, reason: "invalid" };
  }
  // With site names off the name is not even looked at.
  if (!siteNames) return { keep: false, reason: "site_disabled" };
  const visit = urlPayload.safeParse(event.payload);
  const host = visit.success ? strictHost(visit.data.host) : null;
  if (!visit.success || !host) return { keep: false, reason: "invalid" };
  if (isExcludedSiteHost(host)) return { keep: false, reason: "excluded" };
  // The shape v1 stores, so every reader of ActivityEvent and WebVisit works for both versions.
  return { keep: true, payload: { url: host, domain: host, blocked: visit.data.blocked } };
}

const PAUSED: Judgement = { keep: false, reason: "service_paused" };

interface GapOutcome {
  outcome: "applied" | "duplicate";
  /** Reported in the server log only. */
  notice?: "activity_counter_seq_gap" | "activity_counter_delta_mismatch";
}

/** ADR-0068 §7: adds one batch of gap numbers exactly once. The conditional UPDATE decides, also between two requests. */
async function applyGapCounters(tx: Prisma.TransactionClient, deviceId: string, c: GapCounters, now: Date): Promise<GapOutcome> {
  await tx.$executeRaw`
    INSERT INTO "ActivityGapCounter" ("deviceId", "updatedAt") VALUES (${deviceId}, ${now})
    ON CONFLICT ("deviceId") DO NOTHING`;
  // Read for the log line only. It never decides whether the batch counts.
  const before = await tx.activityGapCounter.findUnique({ where: { deviceId }, select: { lastSeq: true } });
  const applied = await tx.$queryRaw<Array<{ lastSeq: number }>>`
    UPDATE "ActivityGapCounter" SET
      "lastSeq" = ${c.seq},
      "lastDroppedUrl" = ${c.droppedUrl}, "lastDroppedLock" = ${c.droppedLock},
      "lastExpiredUrl" = ${c.expiredUrl}, "lastExpiredLock" = ${c.expiredLock},
      "droppedUrl" = "droppedUrl" + ${c.droppedUrl}, "droppedLock" = "droppedLock" + ${c.droppedLock},
      "expiredUrl" = "expiredUrl" + ${c.expiredUrl}, "expiredLock" = "expiredLock" + ${c.expiredLock},
      "updatedAt" = ${now}
    WHERE "deviceId" = ${deviceId} AND "lastSeq" < ${c.seq}
    RETURNING "lastSeq"`;
  if (applied.length > 0) {
    return { outcome: "applied", ...(c.seq > (before?.lastSeq ?? 0) + 1 ? { notice: "activity_counter_seq_gap" as const } : {}) };
  }
  const row = await tx.activityGapCounter.findUnique({ where: { deviceId } });
  const differs = row?.lastSeq === c.seq && (
    row.lastDroppedUrl !== c.droppedUrl || row.lastDroppedLock !== c.droppedLock ||
    row.lastExpiredUrl !== c.expiredUrl || row.lastExpiredLock !== c.expiredLock);
  return { outcome: "duplicate", ...(differs ? { notice: "activity_counter_delta_mismatch" as const } : {}) };
}

/**
 * Stores one upload in one transaction: receipts, raw rows, site visits and the gap numbers all land together or not
 * at all. The caller has already checked the device token, that it is the device's own row, and current consent.
 */
export async function recordActivityV2(
  device: { id: string; childId: string },
  batch: ActivityV2Batch,
  now: Date = new Date(),
): Promise<{ reply: ActivityV2Reply; notice?: GapOutcome["notice"] }> {
  const siteNames = siteNamesEnabled();
  return prisma.$transaction(async (tx) => {
    const period = batch.events.length > 0 ? await loadConsentPeriod(device.childId, tx, now) : null;
    // #2024: nothing collected is kept during a pause. The receipt holds the ID and the reason alone, so the phone deletes
    // the event and a repeat after the pause gets the same answer.
    const paused = batch.events.length > 0 && (await isPaused({ childId: device.childId }, tx));
    const judged = new Map(
      batch.events.map((event) => [event.eventId, { event, verdict: paused ? PAUSED : judgeActivityEvent(event, now, siteNames, period) }]),
    );
    const results = new Map<string, ActivityV2Result>();
    if (judged.size > 0) {
      // Sorted, so two uploads that carry the same events in another order wait for each other and never deadlock.
      const inserted = await tx.activityEventReceipt.createManyAndReturn({
        data: [...judged.values()]
          .sort((a, b) => (a.event.eventId < b.event.eventId ? -1 : 1))
          .map(({ event, verdict }) => ({
            deviceId: device.id,
            eventId: event.eventId,
            createdAt: now,
            ...(verdict.keep
              ? { outcome: "stored", storedTs: new Date(event.ts) }
              : { outcome: "discarded", reason: verdict.reason }),
          })),
        skipDuplicates: true,
        select: { eventId: true },
      });
      const fresh: Array<{ ts: string; type: string; payload: Record<string, unknown> }> = [];
      for (const { eventId } of inserted) {
        const { event, verdict } = judged.get(eventId)!;
        if (verdict.keep) {
          const ts = new Date(event.ts).toISOString();
          fresh.push({ ts, type: event.type, payload: verdict.payload });
          results.set(eventId, { eventId, outcome: "stored", storedTs: ts });
        } else {
          results.set(eventId, { eventId, outcome: "discarded", reason: verdict.reason });
        }
      }
      const seen = [...judged.keys()].filter((eventId) => !results.has(eventId));
      if (seen.length > 0) {
        const receipts = await tx.activityEventReceipt.findMany({ where: { deviceId: device.id, eventId: { in: seen } } });
        for (const r of receipts) {
          results.set(r.eventId, r.outcome === "stored" && r.storedTs
            ? { eventId: r.eventId, outcome: "duplicate", storedTs: r.storedTs.toISOString() }
            : { eventId: r.eventId, outcome: "discarded", reason: r.reason as DiscardReason });
        }
      }
      if (fresh.length > 0) {
        await tx.activityEvent.createMany({
          data: fresh.map((e) => ({
            childId: device.childId,
            deviceId: device.id,
            ts: new Date(e.ts),
            type: e.type,
            payload: e.payload as Prisma.InputJsonValue,
          })),
        });
        // Neither type carries usage minutes, so no family calendar is involved: this writes the site visits.
        await recordActivityUsage(device.childId, device.id, fresh, { siteNames, at: now, tx });
      }
    }
    const gap = batch.counters ? await applyGapCounters(tx, device.id, batch.counters, now) : undefined;
    // An ID with neither a new receipt nor an old one lost its receipt to the cleanup between the two statements.
    // Nothing was stored for it, so the phone asks again.
    const ordered = batch.events.map(({ eventId }): ActivityV2Result => results.get(eventId) ?? { eventId, outcome: "retry" });
    return {
      reply: {
        accepted: ordered.filter((r) => r.outcome === "stored" || r.outcome === "duplicate").length,
        results: ordered,
        ...(batch.counters && gap ? { counters: { seq: batch.counters.seq, outcome: gap.outcome } } : {}),
      },
      ...(gap?.notice ? { notice: gap.notice } : {}),
    };
  });
}

/** Deletes receipts older than 8 days in small batches, so a busy table is never locked for long. */
export async function purgeActivityReceipts(now: Date = new Date(), batchSize = PURGE_BATCH): Promise<number> {
  const cutoff = new Date(now.getTime() - ACTIVITY_RECEIPT_RETENTION_MS);
  let deleted = 0;
  for (;;) {
    const n = await prisma.$executeRaw`
      DELETE FROM "ActivityEventReceipt" WHERE ("deviceId", "eventId") IN (
        SELECT "deviceId", "eventId" FROM "ActivityEventReceipt" WHERE "createdAt" < ${cutoff}
        ORDER BY "createdAt" LIMIT ${batchSize} FOR UPDATE SKIP LOCKED)`;
    deleted += n;
    if (n < batchSize) return deleted;
  }
}
