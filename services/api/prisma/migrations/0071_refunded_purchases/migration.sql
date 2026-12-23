-- #620: a refunded store purchase never grants a plan again, including one no family was bound to yet.
CREATE TABLE "refunded_purchases" (
  "source" TEXT NOT NULL,
  "store_ref" CHAR(64) NOT NULL,
  "created_at" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "refunded_purchases_pkey" PRIMARY KEY ("source", "store_ref")
);
