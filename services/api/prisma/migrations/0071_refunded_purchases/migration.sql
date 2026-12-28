-- #620: a refunded store purchase never grants a plan again, including one no family was bound to yet.
CREATE TABLE "refunded_purchases" (
  "source" TEXT NOT NULL,
  "store_ref" CHAR(64) NOT NULL,
  "created_at" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "refunded_purchases_pkey" PRIMARY KEY ("source", "store_ref")
);

-- A purchase a newer paid one replaced never grants again either, whatever order the store's notices arrive in.
CREATE TABLE "replaced_purchases" (
  "source" TEXT NOT NULL,
  "store_ref" CHAR(64) NOT NULL,
  "family_id" TEXT NOT NULL,
  "created_at" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "replaced_purchases_pkey" PRIMARY KEY ("source", "store_ref", "family_id"),
  CONSTRAINT "replaced_purchases_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "Family"("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE INDEX "replaced_purchases_family_id_idx" ON "replaced_purchases"("family_id");
