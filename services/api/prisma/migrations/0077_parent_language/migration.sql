-- #2027: the language a parent's app shows, so an SOS email or text is written in it. Nullable, no backfill.
ALTER TABLE "Parent" ADD COLUMN "language" TEXT;
