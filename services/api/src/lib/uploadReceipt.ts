import { createHmac, randomUUID } from "node:crypto";
import type { Alert, Prisma, SocialEvent } from "@prisma/client";
import { prisma } from "../db.js";
import type { Severity, Verdict } from "./aiEngine.js";
import { notifyParentsOfAlert } from "./push/notify.js";
import { getContactKeySalt, waitingSourceEventIds } from "./socialAlertWindow.js";

/**
 * A message or search sent again after a lost reply counts once (ADR-0089, #1603).
 *
 * The phone gives every item an ID of its own and keeps it over all attempts. The receipt for (device, route, ID) says
 * what became of it. The check takes seconds and can't sit in one transaction, so a receipt has three states:
 *
 * - claimed: `flagged` is null. One request is checking the item; another one with the same ID gets a 503.
 * - stored:  `flagged` is set, written in the transaction that stored the event. Its alert may still be owed.
 * - done:    nothing was flagged, or the event's `alertSettledAt` is set. A repeat gets the stored answer.
 *
 * A claim runs out after [CLAIM_MS]. Then a repeat takes over with a token of its own, and the first request can no
 * longer store anything.
 */
export type UploadRoute = "scan" | "search";

export const CLAIM_MS = 60_000;
/** One day longer than a phone keeps anything it still has to send. Change it only together with the phone's limit. */
export const UPLOAD_RECEIPT_RETENTION_MS = 8 * 86_400_000;
const PURGE_BATCH = 5_000;

/** The reply while an item isn't finished, or when the server failed on it: the phone keeps it and tries later. */
export const UPLOAD_UNFINISHED = "try_again";
/** The ID already belongs to other content. The phone gives the item a new ID, once, and sends it again. */
export const EVENT_ID_REUSED = "event_id_reused";

export interface UploadClaim {
  deviceId: string;
  route: UploadRoute;
  eventId: string;
  token: string;
}

type Db = Pick<Prisma.TransactionClient, "uploadReceipt">;

export type ClaimResult =
  /** `event`: already stored by an earlier attempt whose alert is still owed. */
  | { kind: "run"; claim: UploadClaim; event: SocialEvent | null }
  | { kind: "answered"; answer: Verdict }
  | { kind: "busy" }
  | { kind: "reused" };

/** Keyed, so the receipt can't be used to guess what a child wrote. */
export function uploadFingerprint(childId: string, route: UploadRoute, content: ReadonlyArray<string | null>): string {
  return createHmac("sha256", getContactKeySalt())
    .update(JSON.stringify(["osra:upload-receipt:v1", childId, route, ...content]))
    .digest("hex");
}

export async function claimUpload(
  id: { deviceId: string; route: UploadRoute; eventId: string },
  fingerprint: string,
): Promise<ClaimResult> {
  const { deviceId, route, eventId } = id;
  const key = { deviceId, route, eventId };
  const claim: UploadClaim = { ...key, token: randomUUID() };
  const claimedAt = new Date();
  const created = await prisma.uploadReceipt.createMany({
    data: [{ ...key, fingerprint, claimToken: claim.token, claimedAt }], skipDuplicates: true,
  });
  if (created.count === 1) return { kind: "run", claim, event: null };

  const read = async () => {
    const receipt = await prisma.uploadReceipt.findUnique({ where: { deviceId_route_eventId: key } });
    const event = receipt?.socialEventId ? await prisma.socialEvent.findUnique({ where: { id: receipt.socialEventId } }) : null;
    // An event that is gone was deleted since: its alert isn't owed any more.
    const done = receipt?.flagged === false || (receipt?.flagged === true && (!event || event.alertSettledAt !== null));
    return { receipt, event, done };
  };
  // Severity and concern types stand in the event only, never beside the phone's ID. Without the event they are gone.
  const answered = ({ receipt, event }: Awaited<ReturnType<typeof read>>): ClaimResult => ({
    kind: "answered",
    answer: { flagged: receipt?.flagged === true, severity: (event?.severity ?? "info") as Severity, concernTypes: event?.concernTypes ?? [] },
  });

  const first = await read();
  if (!first.receipt) return { kind: "busy" };
  if (first.receipt.fingerprint !== fingerprint) return { kind: "reused" };
  if (first.done) return answered(first);

  const taken = await prisma.uploadReceipt.updateMany({
    where: { ...key, claimToken: first.receipt.claimToken, claimedAt: { lt: new Date(claimedAt.getTime() - CLAIM_MS) } },
    data: { claimToken: claim.token, claimedAt },
  });
  if (taken.count !== 1) return { kind: "busy" };
  // Read again: the earlier request may have stored the event, or finished its alert, just before the takeover.
  const now = await read();
  if (!now.receipt) return { kind: "busy" };
  if (now.done) return answered(now);
  return { kind: "run", claim, event: now.event };
}

/**
 * Writes the answer, in the transaction that stores the event. Throws when another request has taken over, so that
 * transaction is rolled back and nothing is stored twice. It also starts the claim's time again, for the alert.
 */
export async function storeUploadAnswer(db: Db, claim: UploadClaim, flagged: boolean, socialEventId?: string): Promise<void> {
  const { token, ...key } = claim;
  const written = await db.uploadReceipt.updateMany({
    where: { ...key, claimToken: token },
    data: { flagged, socialEventId: socialEventId ?? null, claimedAt: new Date() },
  });
  if (written.count !== 1) throw new Error("upload claim was taken over");
}

/** Gives the claim back after a failure or a refusal, so the next attempt doesn't wait for it to run out. */
export async function releaseUpload(claim: UploadClaim): Promise<void> {
  const { token, ...key } = claim;
  const mine = { ...key, claimToken: token };
  await prisma.uploadReceipt.deleteMany({ where: { ...mine, flagged: null } });
  await prisma.uploadReceipt.updateMany({ where: mine, data: { claimedAt: new Date(0) } });
}

/** Marks that an event's alert is dealt with. Without the mark a repeat looks for the alert once more. */
export async function settleAlert(socialEventId: string): Promise<void> {
  await prisma.socialEvent.updateMany({ where: { id: socialEventId, alertSettledAt: null }, data: { alertSettledAt: new Date() } });
}

/**
 * For an event whose alert is still owed: whether an alert already counts it, because the server stopped between the
 * alert and its mark. Then the event isn't counted again. The push may be what was missing, so the alert is announced
 * once more if this event was to notify, with the same delivery as before.
 */
export async function finishCountedAlert(familyId: string, event: SocialEvent, childName: string): Promise<boolean> {
  const mark = JSON.stringify([event.id]);
  const [alert] = await prisma.$queryRaw<Alert[]>`
    SELECT * FROM "Alert"
    WHERE "childId" = ${event.childId} AND "createdAt" >= ${new Date(event.createdAt.getTime() - 86_400_000)}
      AND ("metadata"->>'primarySocialEventId' = ${event.id} OR "metadata"->'appliedDeferredIds' @> ${mark}::jsonb)
    ORDER BY "createdAt" DESC LIMIT 1`;
  if (!alert) return false;
  if (!alert.heldDuringSetup && wasToNotify(alert, event)) await notifyParentsOfAlert(familyId, alert, childName);
  return true;
}

function wasToNotify(alert: Alert, event: SocialEvent): boolean {
  const metadata = (alert.metadata ?? {}) as Record<string, unknown>;
  const critical = event.severity === "critical";
  // A search alert notifies when it opens and when it becomes critical. Only chat alerts keep `pushedCount`.
  if (typeof metadata.pushedCount !== "number") return critical || metadata.primarySocialEventId === event.id;
  // ADR-0091: nobody was told about this alert yet, or the event waits for the summary.
  if (metadata.pushDeliverySeq === 0) return false;
  const count = typeof metadata.flaggedCount === "number" ? metadata.flaggedCount : 1;
  const waiting = waitingSourceEventIds(metadata, count, metadata.pushedCount);
  // Past 25 waiting messages the alert no longer names them.
  return waiting ? !waiting.includes(event.id) : critical || metadata.summaryPending !== true;
}

/** Deletes old receipts in small batches, so a busy table is never locked for long. */
export async function purgeUploadReceipts(now: Date = new Date(), batchSize = PURGE_BATCH): Promise<number> {
  const cutoff = new Date(now.getTime() - UPLOAD_RECEIPT_RETENTION_MS);
  let deleted = 0;
  for (;;) {
    const n = await prisma.$executeRaw`
      DELETE FROM "UploadReceipt" WHERE ("deviceId", "route", "eventId") IN (
        SELECT "deviceId", "route", "eventId" FROM "UploadReceipt" WHERE "createdAt" < ${cutoff}
        ORDER BY "createdAt" LIMIT ${batchSize} FOR UPDATE SKIP LOCKED)`;
    deleted += n;
    if (n < batchSize) return deleted;
  }
}
