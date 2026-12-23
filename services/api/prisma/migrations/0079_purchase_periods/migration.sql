-- #621: the App Store keeps one purchase id for life, so a row also names the paid period it stands for. All new
-- columns are nullable: a row without them learns its period from the next message about it.
ALTER TABLE "family_purchases" ADD COLUMN "period_ref" CHAR(64), ADD COLUMN "period_started_at" TIMESTAMPTZ(3);

-- What the store last said about a refunded period apart from the refund, so a reversal gives back exactly that.
ALTER TABLE "family_purchases" ADD COLUMN "held_coverage" JSONB;

-- A refund and its reversal can arrive in either order, so the store's own time decides which one stands.
ALTER TABLE "refunded_purchases" ADD COLUMN "decided_at" TIMESTAMPTZ(3), ADD COLUMN "reversed" BOOLEAN NOT NULL DEFAULT false;
