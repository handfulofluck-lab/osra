import { createHash, randomBytes } from "node:crypto";
import { Prisma, type PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";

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

async function lockParent(tx: VerificationTransaction, parentId: string): Promise<boolean> {
  const [parent] = await tx.$queryRaw<Array<{ id: string }>>`
    SELECT id FROM "Parent" WHERE id = ${parentId} FOR UPDATE
  `;
  return parent !== undefined;
}

/** Issue one current link. The parent lock makes cooldown, cap and supersession one serialized decision. */
export async function issueEmailVerificationLink(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<IssuedEmailVerificationLink> {
  return inTransaction(client, async (tx) => {
    if (!(await lockParent(tx, parentId))) throw new Error("parent_not_found");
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
    await tx.emailVerificationToken.create({
      data: {
        parentId,
        tokenHash: hashEmailVerificationToken(rawToken),
        expiresAt,
        createdAt: now,
      },
    });
    return { rawToken, expiresAt };
  });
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
    return "verified";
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

/** Forget an unsent live link under the issuance/reset lock; spent rows remain for resend accounting. */
export async function dropEmailVerificationLink(
  parentId: string,
  client: EmailVerificationClient = prisma,
): Promise<void> {
  await inTransaction(client, async (tx) => {
    if (!(await lockParent(tx, parentId))) return;
    await tx.emailVerificationToken.deleteMany({ where: { parentId, usedAt: null } });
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
    return "verified";
  });
}
