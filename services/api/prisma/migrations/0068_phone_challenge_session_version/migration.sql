-- osra-security#151 (the session fence point from private review): a sign-in text-message challenge records the
-- sessions version of the account whose password check created it. Nullable, no default, no backfill: other
-- purposes leave it empty, and an open sign-in challenge written before this column is refused at verify
-- (it expires within 10 minutes anyway). Numbered 0068 so it sorts after #1775's 0067; the two touch
-- different tables.
ALTER TABLE "PhoneVerificationChallenge" ADD COLUMN "parentSessionVersion" INTEGER;
