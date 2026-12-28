# ADR-0082: Store less with a parent's vote

- **Status:** proposed
- **Date:** 2026-12-23
- **Deciders:** Karim (ruling D6 on #1375)
- **Supersedes:** decisions 3 and 5 of [ADR-0044](0044-parent-feedback-on-flagged-messages.md). Its other decisions stand.

## Context

ADR-0044 stores a parent's vote with the model's language, score, cutoff, decision path and severity. The legal pack
asks OSRA to keep only what the vote needs. The evaluation uses the verdict, the category and the model version.

## Decision

1. A vote stores the verdict, the category and the model version. It never copies message text. No vote goes to logs,
   Redis, push payloads or analytics.
2. Language, score, cutoff, decision path and severity are no longer written.
3. Counts are grouped by category and model version. Groups with fewer than five current votes stay hidden, and a
   withdrawn vote disappears on the next read.
4. The five unused columns stay in the table, empty for new votes. Migration 0101 clears
   them in votes stored earlier, and a later migration removes the columns, once no server runs an image from before this
   change (#2301).

## Consequences

- Less is stored about each child's message.
- The evaluation can no longer compare languages or decision paths.
- Votes stored before this change keep the old values until migration 0101 runs. The values cannot be brought back.
- Copies of the database made before migration 0101 keep the old values until each copy reaches its deletion date. On the
  test server these are the named snapshots.
