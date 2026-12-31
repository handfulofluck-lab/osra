-- #2024: whether a family's protection is paused because a payment failed. No row means it never was. Nothing is
-- deleted by a pause, and nothing here decides a plan: that stays in family_purchases.
CREATE TABLE "service_pauses" (
  "family_id" TEXT NOT NULL,
  "state" TEXT NOT NULL DEFAULT 'running',
  "version" INTEGER NOT NULL DEFAULT 0,
  "since" TIMESTAMPTZ(3) NOT NULL,
  "source" TEXT,
  "store_ref" CHAR(64),
  "pauses_at" TIMESTAMPTZ(3),
  "warned_at" TIMESTAMPTZ(3),
  "last_paused_at" TIMESTAMPTZ(3),
  "excused_ref" CHAR(64),
  CONSTRAINT "service_pauses_pkey" PRIMARY KEY ("family_id"),
  CONSTRAINT "service_pauses_state_check" CHECK ("state" IN ('running', 'paused')),
  CONSTRAINT "service_pauses_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "Family"("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE INDEX "service_pauses_pauses_at_idx" ON "service_pauses"("pauses_at");

-- One row per parent for the pause that is coming. sent_at is empty when the address refused the e-mail for good.
CREATE TABLE "pause_warnings" (
  "family_id" TEXT NOT NULL,
  "parent_id" TEXT NOT NULL,
  "sent_at" TIMESTAMPTZ(3),
  CONSTRAINT "pause_warnings_pkey" PRIMARY KEY ("family_id", "parent_id"),
  CONSTRAINT "pause_warnings_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "service_pauses"("family_id") ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT "pause_warnings_parent_id_fkey" FOREIGN KEY ("parent_id") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE
);

-- One row. The lease lets one server do the work at a time; stopped_at holds every new pause until a person releases it.
CREATE TABLE "pause_control" (
  "id" INTEGER NOT NULL DEFAULT 1,
  "lease_until" TIMESTAMPTZ(3) NOT NULL,
  "stopped_at" TIMESTAMPTZ(3),
  "released_at" TIMESTAMPTZ(3),
  CONSTRAINT "pause_control_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "pause_control_one_row" CHECK ("id" = 1)
);
INSERT INTO "pause_control" ("id", "lease_until") VALUES (1, 'epoch');
