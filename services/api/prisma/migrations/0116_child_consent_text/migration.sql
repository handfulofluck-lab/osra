-- The child's consent record also keeps which text the parent was shown. Three empty columns: no row changes, and the API
-- before this change runs on it unchanged. Records that exist stay empty, because nobody can prove what was shown.
-- Rollback: drop the three columns.
ALTER TABLE "ConsentRecord" ADD COLUMN "textVersion" TEXT, ADD COLUMN "textLocale" TEXT, ADD COLUMN "textHash" CHAR(64);
