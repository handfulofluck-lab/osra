-- osra-security#230: a Google refund that waits because Play could not say which order is current. Hashes and times
-- only: no price, no family, no account. The row goes when Play's answer has been applied.
CREATE TABLE "unanswered_refunds" (
  "source" TEXT NOT NULL,
  "store_ref" CHAR(64) NOT NULL,
  "period_ref" VARCHAR(64) NOT NULL DEFAULT '',
  "refunded_at" TIMESTAMPTZ(3) NOT NULL,
  "first_tried_at" TIMESTAMPTZ(3) NOT NULL,
  "tries" INTEGER NOT NULL DEFAULT 1,
  "next_try_at" TIMESTAMPTZ(3) NOT NULL,
  CONSTRAINT "unanswered_refunds_pkey" PRIMARY KEY ("source", "store_ref", "period_ref")
);
