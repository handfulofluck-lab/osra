-- #1477: the parent's consent for a US child under 13. New tables only; nothing is written while the step is off.
-- Rollback: DROP TABLE "us_child_consents"; DROP TABLE "family_charges";

-- One row each time a parent opens the notice for a child: which text, when it was emailed, agreed to and completed.
CREATE TABLE "us_child_consents" (
  "id" TEXT NOT NULL,
  "child_id" TEXT NOT NULL,
  "parent_id" TEXT NOT NULL,
  "notice_version" TEXT NOT NULL,
  "notice_hash" CHAR(64) NOT NULL,
  "opened_at" TIMESTAMPTZ(3) NOT NULL,
  "notice_emailed_at" TIMESTAMPTZ(3),
  "notice_message_id" TEXT,
  "agreed_at" TIMESTAMPTZ(3),
  "withdrawn_at" TIMESTAMPTZ(3),
  "confirmed_at" TIMESTAMPTZ(3),
  "charge_id" TEXT,
  "consent_record_id" TEXT,
  CONSTRAINT "us_child_consents_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "us_child_consents_child_id_fkey" FOREIGN KEY ("child_id") REFERENCES "Child"("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE INDEX "us_child_consents_child_id_withdrawn_at_idx" ON "us_child_consents"("child_id", "withdrawn_at");

-- One row for each paid period of a family with such a child: what the store charged, and the email about it.
CREATE TABLE "family_charges" (
  "id" TEXT NOT NULL,
  "family_id" TEXT NOT NULL,
  "source" TEXT NOT NULL,
  "store_ref" CHAR(64) NOT NULL,
  "period_ref" CHAR(64) NOT NULL,
  "verdict" TEXT NOT NULL DEFAULT 'unread',
  "product_id" TEXT,
  "amount" TEXT,
  "currency" CHAR(3),
  "charged_at" TIMESTAMPTZ(3),
  "order_ref_enc" TEXT,
  "emailed_at" TIMESTAMPTZ(3),
  "message_id" TEXT,
  "tries" INTEGER NOT NULL DEFAULT 0,
  "next_try_at" TIMESTAMPTZ(3),
  "created_at" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "family_charges_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "family_charges_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "Family"("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "family_charges_source_period_ref_key" ON "family_charges"("source", "period_ref");
CREATE INDEX "family_charges_family_id_idx" ON "family_charges"("family_id");
CREATE INDEX "family_charges_next_try_at_idx" ON "family_charges"("next_try_at");
