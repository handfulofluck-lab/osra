# ADR-0100: AI model learning by country, age and three separate releases

- **Status:** proposed (2027-01-01)
- **Deciders:** Karim (countries, use of votes), the legal thread (age, wording), Ahmed (server)
- **Builds on:** ADR-0050 (training samples), ADR-0059 with its amendment of 24 December (the screen and its ledger)

## Context

The separate screen for AI model learning (Approval 2) had one rule for all countries apart from the US. Stored samples
still asked the retired short box. Karim decided on 1 January 2027 that data of families in the US, the EU and the UK is
never used to train or test OSRA's models, and that parents' "Concerning" and "Not concerning" show how well the alerts work.

## Decision

1. **Countries.** AI learning is open for the markets `OTHER` and `PK` only. Region and time zone both count. One of them in
   a closed country closes it, and so does a place that is unknown or contradictory. One function answers
   (`aiLearningCountryOpen`) where the screen is offered, a yes is saved, a message is stored and the monthly batch is
   written, and when a family moves. No environment variable opens a country. This holds on the test server too.
2. **A move** into a closed country deletes the family's stored samples in the same transaction.
3. **The ledger decides.** A sample needs the voting parent's Approval 2 for that child, for flagged messages and for
   training. An old yes to the retired box stores nothing.
4. **The owner says yes** (ADR-0059 D5). Every parent can say no. A no deletes that parent's samples.
5. **Children under 13** stay out of storing and training in every country until the lawyer has answered. An unknown date of
   birth counts as under 13. A date corrected to under 13 deletes the child's stored messages with the same save. The screen itself doesn't depend on the age.
6. **Names.** Links, addresses, handles, long numbers and the names OSRA knows (sender, group, parents, children) are
   replaced before a message is stored.
7. **Three releases** in `LEGAL_FLAGS`, all off on the live server: `ai_learning_box` (show the screen),
   `ai_learning_collection` (store and export) and `ai_vote_counts` (count votes). A yes given while collecting is closed is
   a real yes, noted as `pending_release`, and the server tells the app that nothing is collected yet.
8. **Counting votes** gives numbers by week, topic and AI version, from five votes up. No message, no name, no family, no
   language. It has a country list of its own, today the same two markets, and still needs Approval 2.

9. **A yes can always be taken back.** `POST /v1/me/consents/approval2/withdraw` ends Approval 2 for the account and every
   child, and a yes to the retired box, in one transaction. It needs no text version, no tick and no confirmed address, and it
   works with an app that is otherwise told to update (ADR-0034). Every parent can use it for their own yes.
10. **A late yes stays out.** A yes names the newest choice its page showed (`revision`). When another choice was stored since
   then, it is refused with `approval2_changed`. Choices of one parent are stored one after the other. So turning off
   always writes a row, also when nothing was on.

## Alternatives

- **Environment variables for countries.** Rejected: a setting could open a country without a review.
- **One release for everything.** Rejected: the screen could then only appear together with collecting.
- **Language in the counts.** Left out: votes don't store it (#1375, D6).

## Consequences

- A yes names the market it was given in. After a move between `OTHER` and `PK` it counts for nothing until the parent says yes again.
- Votes of a parent who isn't the owner are never counted or stored for training.
- Names that OSRA doesn't know can stay in a stored message. It remains personal data, encrypted and limited in time.
- The switch `CONSENT_AI_IMPROVEMENT_VISIBLE` stays refused in production until the release step for the screen.
