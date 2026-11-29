-- #1305 item 13 / ADR-0052: additive parent phone verification and phone-code (SMS) 2FA.
-- Phone numbers are intentionally NOT globally unique (parents authenticate by email + password).

ALTER TABLE "Parent"
    ADD COLUMN "phoneNumber" TEXT,
    ADD COLUMN "phoneVerifiedAt" TIMESTAMP(3),
    ADD COLUMN "mfaSmsEnabled" BOOLEAN NOT NULL DEFAULT false;

CREATE TABLE "PhoneVerificationChallenge" (
    "id" TEXT NOT NULL,
    "parentId" TEXT NOT NULL,
    "purpose" TEXT NOT NULL,
    "targetPhone" TEXT NOT NULL,
    "codeDigest" CHAR(64) NOT NULL,
    "expiresAt" TIMESTAMP(3) NOT NULL,
    "attempts" INTEGER NOT NULL DEFAULT 0,
    "lockedAt" TIMESTAMP(3),
    "usedAt" TIMESTAMP(3),
    "invalidatedAt" TIMESTAMP(3),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "PhoneVerificationChallenge_pkey" PRIMARY KEY ("id"),
    CONSTRAINT "PhoneVerificationChallenge_parentId_fkey" FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "PhoneVerificationChallenge_parentId_purpose_idx" ON "PhoneVerificationChallenge"("parentId", "purpose");
CREATE INDEX "PhoneVerificationChallenge_expiresAt_idx" ON "PhoneVerificationChallenge"("expiresAt");
