-- #815: the server can ask the store again about a purchase whose notice got lost. Nullable: a row without the
-- encrypted reference gets it from the next message about it, and is never asked about until then.
ALTER TABLE "family_purchases" ADD COLUMN "store_ref_enc" TEXT, ADD COLUMN "next_check_at" TIMESTAMPTZ(3),
  ADD COLUMN "store_news_at" TIMESTAMPTZ(3);
