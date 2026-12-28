-- #1305 item 12 / ADR-0051: durable parent mailbox proof and single-use verification links.
-- Raw 32-byte tokens exist only in email and confirmation requests; only their SHA-256 digests are stored.
ALTER TABLE "Parent"
  ADD COLUMN "emailVerifiedAt" TIMESTAMP(3),
  ADD COLUMN "emailVerificationRequiredAt" TIMESTAMP(3);

CREATE TABLE "EmailVerificationToken" (
  "id"        TEXT NOT NULL,
  "parentId"  TEXT NOT NULL,
  "tokenHash" TEXT NOT NULL,
  "expiresAt" TIMESTAMP(3) NOT NULL,
  "usedAt"    TIMESTAMP(3),
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

  CONSTRAINT "EmailVerificationToken_pkey" PRIMARY KEY ("id")
);

CREATE UNIQUE INDEX "EmailVerificationToken_tokenHash_key" ON "EmailVerificationToken"("tokenHash");
CREATE INDEX "EmailVerificationToken_parentId_createdAt_idx" ON "EmailVerificationToken"("parentId", "createdAt");
ALTER TABLE "EmailVerificationToken" ADD CONSTRAINT "EmailVerificationToken_parentId_fkey"
  FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE;
