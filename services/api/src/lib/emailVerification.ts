import { createHash, randomBytes } from "node:crypto";
import { Prisma, type PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";
import { startTrialOfParent } from "./trial.js";

export const EMAIL_VERIFICATION_TTL_MS = 24 * 60 * 60 * 1000;
export const EMAIL_VERIFICATION_RESEND_COOLDOWN_MS = 60 * 1000;
export const EMAIL_VERIFICATION_DAILY_CAP = 5;

export const EMAIL_VERIFICATION_TOKEN_PATTERN = /^[a-f0-9]{64}$/;

export class EmailVerificationResendError extends Error {
  constructor(readonly code: "email_verification_cooldown" | "email_verification_daily_cap") {
    super(code);
    this.name = "EmailVerificationResendError";
  }
}

export interface IssuedEmailVerificationLink {
  id: string;
  rawToken: string;
  expiresAt: Date;
}

type EmailVerificationClient = PrismaClient | Prisma.TransactionClient;
type VerificationTransaction = Prisma.TransactionClient;

async function inTransaction<T>(
  client: EmailVerificationClient,
  run: (tx: VerificationTransaction) => Promise<T>,
): Promise<T> {
  const root = client as PrismaClient;
  return typeof root.$transaction === "function"
    ? root.$transaction(run)
    : run(client as VerificationTransaction);
}

const hashEmailVerificationToken = (rawToken: string) =>
  createHash("sha256").update(rawToken).digest("hex");

/** Read-only liveness check for the confirmation GET; only the POST may spend the row. */
export async function isEmailVerificationTokenLive(
  rawToken: string,
  client: EmailVerificationClient = prisma,
): Promise<boolean> {
  if (!EMAIL_VERIFICATION_TOKEN_PATTERN.test(rawToken)) return false;
  const row = await client.emailVerificationToken.findUnique({
    where: { tokenHash: hashEmailVerificationToken(rawToken) },
    select: { expiresAt: true, usedAt: true },
  });
  return row !== null && row.usedAt === null && row.expiresAt > new Date();
}

async function lockParent(tx: VerificationTransaction, parentId: string): Promise<boolean> {
  const [parent] = await tx.$queryRaw<Array<{ id: string }>>`
    SELECT id FROM "Parent" WHERE id = ${parentId} FOR UPDATE
  `;
  return parent !== undefined;
}

async function issueWithLockedParent(
  tx: VerificationTransaction,
  parentId: string,
): Promise<IssuedEmailVerificationLink> {
  const now = new Date();
  const recent = await tx.emailVerificationToken.findMany({
    where: { parentId, createdAt: { gte: new Date(now.getTime() - EMAIL_VERIFICATION_TTL_MS) } },
    orderBy: { createdAt: "desc" },
    select: { createdAt: true },
  });
  const latest = recent[0];
  if (latest && now.getTime() - latest.createdAt.getTime() < EMAIL_VERIFICATION_RESEND_COOLDOWN_MS) {
    throw new EmailVerificationResendError("email_verification_cooldown");
  }
  if (recent.length >= EMAIL_VERIFICATION_DAILY_CAP) {
    throw new EmailVerificationResendError("email_verification_daily_cap");
  }

  await tx.emailVerificationToken.updateMany({
    where: { parentId, usedAt: null },
    data: { usedAt: now },
  });
  const rawToken = randomBytes(32).toString("hex");
  const expiresAt = new Date(now.getTime() + EMAIL_VERIFICATION_TTL_MS);
  const created = await tx.emailVerificationToken.create({
    data: {
      parentId,
      tokenHash: hashEmailVerificationToken(rawToken),
      expiresAt,
      createdAt: now,
    },
  });
  return { id: created.id, rawToken, expiresAt };
}

/** Issue one current link. The parent lock makes cooldown, cap and supersession one serialized decision. */
export async function issueEmailVerificationLink(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<IssuedEmailVerificationLink> {
  return inTransaction(client, async (tx) => {
    if (!(await lockParent(tx, parentId))) throw new Error("parent_not_found");
    return issueWithLockedParent(tx, parentId);
  });
}

/** Lock eligibility and recipient together with issuance; the route sends this snapshot only after commit. */
export async function issueEmailVerificationLinkIfUnverified(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<(IssuedEmailVerificationLink & { recipientEmail: string }) | null> {
  return inTransaction(client, async (tx) => {
    const [parent] = await tx.$queryRaw<Array<{ id: string; email: string; emailVerifiedAt: Date | null }>>`
      SELECT id, email, "emailVerifiedAt" FROM "Parent" WHERE id = ${parentId} FOR UPDATE
    `;
    if (!parent || parent.emailVerifiedAt) return null;
    const issued = await issueWithLockedParent(tx, parentId);
    return { ...issued, recipientEmail: parent.email };
  });
}

/**
 * #2251: did a confirmation email go out for this account? A link whose email failed is deleted
 * (`dropEmailVerificationLink`), so a remaining row, open or used, means that at least one was sent.
 */
export async function emailVerificationSent(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<boolean> {
  return (await client.emailVerificationToken.count({ where: { parentId } })) > 0;
}

/** Lock the parent before spending, matching reset's order, then record proof in the same transaction. */
export async function consumeEmailVerificationToken(
  rawToken: string,
  client: EmailVerificationClient = prisma,
): Promise<"verified" | "invalid"> {
  if (!EMAIL_VERIFICATION_TOKEN_PATTERN.test(rawToken)) return "invalid";
  const tokenHash = hashEmailVerificationToken(rawToken);
  return inTransaction(client, async (tx) => {
    const row = await tx.emailVerificationToken.findUnique({
      where: { tokenHash },
      select: { parentId: true },
    });
    if (!row) return "invalid";
    if (!(await lockParent(tx, row.parentId))) return "invalid";
    const spent = await tx.emailVerificationToken.updateMany({
      where: { tokenHash, usedAt: null, expiresAt: { gt: new Date() } },
      data: { usedAt: new Date() },
    });
    if (spent.count !== 1) return "invalid";
    await tx.parent.update({
      where: { id: row.parentId },
      data: { emailVerifiedAt: new Date() },
    });
    await startTrialOfParent(row.parentId, tx);
    return "verified";
  });
}

/**
 * A spent mailbox link (password reset, the MFA-reset mailbox step, or a family invitation) proves the current parent
 * address (ADR-0051 §5): mark an unverified parent verified and retire separate verification links, in the
 * caller's transaction. An existing proof time is kept, so the record says when the address was first proved.
 */
export async function verifyEmailFromRecovery(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<void> {
  await inTransaction(client, async (tx) => {
    if (!(await lockParent(tx, parentId))) return;
    const now = new Date();
    await tx.parent.updateMany({ where: { id: parentId, emailVerifiedAt: null }, data: { emailVerifiedAt: now } });
    await startTrialOfParent(parentId, tx);
    await tx.emailVerificationToken.updateMany({
      where: { parentId, usedAt: null },
      data: { usedAt: now },
    });
  });
}

/** Clear mailbox proof and retire outstanding links before an address change. */
export async function resetEmailVerificationForAddressChange(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<void> {
  await inTransaction(client, async (tx) => {
    if (!(await lockParent(tx, parentId))) return;
    const now = new Date();
    await tx.parent.update({
      where: { id: parentId },
      data: { emailVerifiedAt: null, emailVerificationRequiredAt: now },
    });
    await tx.emailVerificationToken.updateMany({
      where: { parentId, usedAt: null },
      data: { usedAt: now },
    });
  });
}

/** Forget only the unsent issued link under the parent lock; a later replacement is a different row. */
export async function dropEmailVerificationLink(
  parentId: string,
  tokenId: string,
  client: EmailVerificationClient = prisma,
): Promise<void> {
  await inTransaction(client, async (tx) => {
    if (!(await lockParent(tx, parentId))) return;
    await tx.emailVerificationToken.deleteMany({ where: { id: tokenId, parentId, usedAt: null } });
  });
}

/**
 * #1319 Task 6 (staging fixture only): mark the parent's address verified without a mailbox, and retire
 * any live links, under the same parent lock as issuance, spending and reset. The caller is the staging
 * route, which refuses unless `stagingEmailVerificationFixtureEnabled()` holds; nothing else may call it.
 */
export async function markEmailVerifiedForStagingFixture(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<"verified" | "missing"> {
  return inTransaction(client, async (tx) => {
    if (!(await lockParent(tx, parentId))) return "missing";
    const now = new Date();
    await tx.emailVerificationToken.updateMany({
      where: { parentId, usedAt: null },
      data: { usedAt: now },
    });
    await tx.parent.update({
      where: { id: parentId },
      data: { emailVerifiedAt: now },
    });
    await startTrialOfParent(parentId, tx);
    return "verified";
  });
}
