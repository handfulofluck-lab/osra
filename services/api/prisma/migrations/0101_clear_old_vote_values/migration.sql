-- #2301 (ruling D6, ADR-0082): a vote keeps the verdict, the category and the model version. Votes stored before
-- #2012 also hold five values about the message; this clears them. No vote is removed, and `lastChangedAt` stays,
-- because the parent changed nothing. Safe to run again: a vote that is already clear is not touched.
-- Not reversible: the old values are gone. The columns themselves go in a later migration.
UPDATE "SocialEventFeedback"
SET "lang" = NULL, "topScore" = NULL, "cutoff" = NULL, "path" = NULL, "severity" = NULL
WHERE num_nonnulls("lang", "topScore", "cutoff", "path", "severity") > 0;
