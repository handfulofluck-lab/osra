-- #1373 (Legal Pack WP3, Schedule 3.6):
-- Independent append-only Approval 2 (Optional Expanded AI Model Learning Consent) ledger.
-- Completely separated from `parent_consent_events` (Approval 1) so neither may be inferred from the other.

CREATE TABLE "approval2_consent_events" (
    "id" TEXT NOT NULL,
    "consent_id" TEXT NOT NULL,
    "event_type" TEXT NOT NULL DEFAULT 'approval2_ai_learning',
    "parent_id" TEXT NOT NULL,
    "child_id" TEXT,
    "state" TEXT NOT NULL,
    "notice_version" TEXT NOT NULL,
    "notice_hash" CHAR(64) NOT NULL,
    "checkbox_wording" TEXT NOT NULL,
    "button_wording" TEXT NOT NULL,
    "locale" TEXT NOT NULL,
    "training_categories" TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[],
    "purposes" TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[],
    "aws_region" TEXT NOT NULL,
    "retention_policy" TEXT NOT NULL,
    "model_rights_disclosed" BOOLEAN NOT NULL DEFAULT true,
    "region" TEXT,
    "verification_method" TEXT,
    "verification_status" TEXT,
    "expires_at" TIMESTAMPTZ(3),
    "intake_stopped_at" TIMESTAMPTZ(3),
    "surface" TEXT NOT NULL,
    "client_version" TEXT,
    "created_at" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "approval2_consent_events_pkey" PRIMARY KEY ("id"),
    CONSTRAINT "approval2_consent_events_state_check" CHECK ("state" IN ('consented', 'declined', 'pending_verification', 'withdrawn', 'expired'))
);

CREATE INDEX "approval2_consent_events_parent_id_child_id_created_at_idx"
    ON "approval2_consent_events"("parent_id", "child_id", "created_at");
CREATE INDEX "approval2_consent_events_consent_id_created_at_idx"
    ON "approval2_consent_events"("consent_id", "created_at");
CREATE INDEX "approval2_consent_events_child_id_idx"
    ON "approval2_consent_events"("child_id");

ALTER TABLE "approval2_consent_events"
    ADD CONSTRAINT "approval2_consent_events_parent_id_fkey"
    FOREIGN KEY ("parent_id") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "approval2_consent_events"
    ADD CONSTRAINT "approval2_consent_events_child_id_fkey"
    FOREIGN KEY ("child_id") REFERENCES "Child"("id") ON DELETE CASCADE ON UPDATE CASCADE;
