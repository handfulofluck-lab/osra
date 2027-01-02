/**
 * #2484: the free trial. Karim, 28 December 2026 (#617): 14 days in every country, without a payment method, started by
 * us, later through the stores. The trial is one row in `family_purchases` with the source `trial`. The unique reference
 * gives a family one, for good, and it keeps when it began and ends.
 */
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { hashStoreRef } from "./entitlement.js";

export const TRIAL_DAYS = 14;
const DAY_MS = 24 * 60 * 60_000;

/** How a new family starts: `own` with the days below, `store` with the trial of Google and Apple, `off` with neither. */
export type TrialMode = "off" | "own" | "store";
export function trialMode(env: NodeJS.ProcessEnv = process.env): TrialMode {
  return env.FREE_TRIAL === "own" || env.FREE_TRIAL === "store" ? env.FREE_TRIAL : "off";
}

/** Start the 14 days, unless this family has had a trial, a plan or a grant. A payment that never cleared is none of them. */
export async function startTrial(familyId: string, tx: Prisma.TransactionClient = prisma, now = new Date()): Promise<void> {
  if (trialMode() !== "own") return;
  if (await tx.familyPurchase.count({ where: { familyId, status: { notIn: ["pending", "abandoned"] } } })) return;
  const { count } = await tx.familyPurchase.createMany({
    data: [{
      familyId, source: "trial", productId: "trial", storeRefHash: hashStoreRef(`trial:${familyId}`), status: "active",
      periodStartedAt: now, expiresAt: new Date(now.getTime() + TRIAL_DAYS * DAY_MS), autoRenews: false, lastVerifiedAt: now, cause: "trial",
    }],
    skipDuplicates: true,
  });
  // Counted per day from the log, to see whether somebody starts one after the other.
  if (count === 1) console.log(JSON.stringify({ event: "trial.started" }));
}

/** The email address is confirmed, the last step of making an account. */
export async function startTrialOfParent(parentId: string, tx: Prisma.TransactionClient): Promise<void> {
  if (trialMode() !== "own") return;
  const parent = await tx.parent.findUnique({ where: { id: parentId }, select: { familyId: true } });
  if (parent) await startTrial(parent.familyId, tx);
}
