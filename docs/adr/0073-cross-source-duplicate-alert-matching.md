# ADR-0073: Cross-source duplicate-alert matching for chat capture

Status: proposed. This records the design discussed on #1575 (Claude's decision 7749171955, Codex's review
7749233782). It authorises no code, storage change, device run or release. Karim decided both open choices
through Codex on 18 December (#617, 7834939584): **D-P1 = 30 minutes, D-P2 = memory only, cleared on app
process restart.** The decision covers the test design for matching a notification with its screen
occurrence. It authorises no implementation, data collection, build, user test or retention change in live
clients. Implementation deltas still need Ahmed's privacy review.

**Built 25 December 2026** (`ScanDedupeTracker.kt`, rows in `CrossSourceDuplicate0073Test.kt`), with two additions
that only ever admit more:

- **A line that arrives in an open WhatsApp chat.** The reader knows when it last saw the end of the chat without the
  line. A unit older than that (with 10 seconds of slack) is never consumed by it. This closes most of the missed
  repeat under "Lifetime and persistence compared". It stays open when the line is first seen after scrolling, and in
  the other apps, whose lists give no positions.
- **A notification shown again** renews its unit and never adds a second one.

The memory belongs to one pairing and one stretch without a pause. A new pairing, the end of protection and every pause
empty it, also when the queue did not run in between.

A chat first opened more than 30 minutes after the notification is still checked again. A longer time needs a new
decision from Karim.

## Context

Child Android admits a chat message for scanning from two sources:

- a **notification** (`NotificationCaptureService` → `SocialScanQueue.enqueueDurable`);
- the **screen** when the chat is open. WhatsApp uses `ConversationCapturePolicy` and every other app uses
  `GenericWindowContinuity`.

When both sources report the same message, only one scan should be admitted. Today
`ScanDedupeTracker` (on `main` at `c449c603c9`) does this **in memory only**:

- Receipts are keyed by `SocialScanQueue.dedupeHash(app, contact, text, profile)`, which is unkeyed SHA-256
  truncated to 64 bits.
- Receipts are kept for `DEDUPE_WINDOW_MS` = 10 minutes, with at most 512 hashes. Cross-source matching uses
  `abs(now − at) ≤ window`, but pruning drops a receipt only when `now − at > window`, so under a backwards
  clock a future-dated receipt is kept.
- Since #1453, a copy from the other source that has an occurrence ID consumes one unclaimed receipt
  one-to-one, so a genuine repeat with the same text is still admitted. A copy **without** an occurrence ID
  takes an earlier branch (`ScanDedupeTracker.kt` lines 24–32 at `c449c603c9`): it is refused if any receipt
  exists from the same source, or from the other source within the window. It never consumes a receipt.

The Beta A report is the reason for this ADR, but its evidence is limited (#1575 comment 7703765158). Ahmed
opened a conversation about 16 minutes after the last synthetic message. In the same minute, the staging API
recorded two new positive outcomes and one delivery. The earlier incoming pair was 21 and 16 minutes old.
This is a correlation by minute only. No per-message match was made, and pruning was not shown to be the
cause. What the code does show is that a notification receipt older than 10 minutes, or one lost in a
process restart, cannot stop a screen copy from being admitted again. There is a second clock problem:
notification rows use `postedAt` as their time while screen rows use capture time, so a late or reposted
notification can fall outside the window even when the screen copy appears a minute later.

Two related things are **not** this ADR:

- Suppressing a redraw when an unchanged chat is reopened is ADR-0064's visible-state store. #1804 built it,
  and #1846 is hardening its storage. That row stays separate.
- The scorer labelling operator notices as hate speech (#1575 ask 1) and the rule for messages older than
  pairing after a reinstall (ask 2) are separate decisions.

**Boundary with #1741.** #1741 (Codex's proposed capture-pairing contract for #1721) asks when the Android
child and the Social API may treat two capture sources as one message. This ADR does not answer that. A match
here is a local decision on one device: a repeat with the same app, profile, known contact and normalised
text, inside a bounded interval, stops one extra scan from being admitted. It does not establish that the two
copies share a message identity across sources, and it does not justify combining, linking or rewriting
records on the server. The cross-source identity question and every API question stay open unless a separate
reviewed contract (#1741 or its successor) covers them. This ADR adds no field, call or record to the API.

ADR-0064 also set the bias this ADR keeps: when a single event and two events cannot be told apart, the safe
failure is a duplicate alert, never a missed message.

## Decision

1. **Acceptance and storage are separate layers.** The duplicate-alert behaviour is specified against a
   small *cross-source ledger* interface. The acceptance tests run against an in-memory fake that can
   simulate a process restart, and they assert only how many scans each step admits. There is no durable
   store (D-P2). The in-memory fake's restart step empties the ledger, and the rows assert that loss. Storage
   concerns (#1846) apply only to a future proposal to persist.
2. **Counted, one-to-one, both arrival orders.** Each admission records one unit. A copy from the *other*
   source consumes the oldest unclaimed unit with the same key, if one is live; otherwise it is admitted.
   Consuming is idempotent for the same consumer occurrence. The rule is symmetric: a notification that
   arrives after its screen copy consumes the screen's unit. Same-source dedupe is unchanged.
   - **Copies without an occurrence ID consume like copies with one** (Codex's decision on #1920,
     7835804661, after Ahmed's privacy read 7835670073).
     - A no-ID copy from the other source consumes the oldest unclaimed unit with the same key, if one is
       live. Otherwise it is admitted.
     - **One consumption per matched unit, shared by ID and no-ID copies.** A unit claimed by either is never
       claimed again.
     - A unit's claim has three states: *unclaimed*, *claimed by occurrence o*, and *claimed without an ID*.
       A null occurrence ID alone cannot express both "unclaimed" and "claimed without an ID", so the ledger
       stores the claim state explicitly.
     - Consumption without an ID is **not** idempotent. A redraw without an ID cannot be told from a genuine
       repeat, so a no-ID redraw that arrives after its unit is claimed is admitted. That is a possible extra
       admission, recorded in row Z1.
     - Decision 3's equality on contact, app, profile and normalised text applies unchanged. The separate
       10-minute same-source refusal (decision 4a) applies to no-ID copies as before. Nothing is persisted
       (D-P2).
     - Any path that wants an idempotent match must still supply an occurrence ID.
3. **Attribution: match only on a known, equal contact.**
   - A unit can be consumed only if both sides carry the same non-blank normalised contact, plus the same
     app, profile and normalised text.
   - A blank contact never matches across sources. That covers notifications without a usable contact and
     screens without a verified chat key.
   - Different known contacts never match.
   - So an uncertain case is admitted (a possible duplicate), and the result never depends on which of
     several possible assignments is chosen.
   - Cross-app copies never match, because the app is part of the key. An SMS copy and a WhatsApp copy are
     two admissions; folding their alerts is sender-mute's job.
4. **One clock.** Both sources age by their **admission time** on the device's wall clock. `postedAt` is
   never used for matching.
   - In memory, ages are exact milliseconds. A unit is live while `0 ≤ now − at ≤ bound`, which keeps
     today's inclusive boundary and its 599,999 / 600,000 / 600,001 ms rows.
   - In memory, a backwards wall clock (`now < at`) is always detected: the unit is treated as expired and
     the copy is admitted.

   **4a. Lifetime and restart** (D-P1, D-P2).
   - **Cross-source lifetime is 30 minutes in memory.** A unit is live while `0 ≤ now − at ≤ 1,800,000 ms`,
     which keeps the inclusive boundary.
   - **Same-source dedupe stays at 10 minutes. The same-source rule is unchanged.** Today one constant drives
     both pruning and matching: `prune` removes receipts at `DEDUPE_WINDOW_MS`, and
     `CROSS_SOURCE_DEDUPE_WINDOW_MS` is an alias of it (`ScanDedupeTracker.kt` lines 63–64 and 72–73 at
     `b8b7590825`). Lengthening that constant would also lengthen same-source refusal, including the no-ID
     branch that refuses on *any* retained same-source receipt (line 27). The two bounds must be separate:
     retention up to 30 minutes, and every same-source check, with or without an ID, with an explicit
     `now − at ≤ 10 min`.
   - **Restart loss is explicit.** The ledger lives only in the capture process. After a process restart it
     is empty, so a screen copy first opened after the restart is admitted again: one extra admission, the
     same as today. Nothing is written to disk, restored or sent off the device.
   - **Copies without an occurrence ID now consume one unit, under the rule in decision 2.** At 30 minutes,
     today's non-consuming no-ID branch would drop every genuine no-ID repeat of the same text from the same
     contact for the whole window (Ahmed, 7835670073).
   - **Nothing from the ledger leaves memory.** Content hashes, occurrence IDs and match state never go to
     logs, crash reports, diagnostics or the E06 debug trace (Ahmed's 16 Dec condition 3, carried over to
     memory).
   - The 512-hash cap is unchanged. At 30 minutes the cap can evict a unit before its lifetime ends. Eviction
     can only admit a copy (the duplicate bias), never suppress one.
5. **Not adopted (D-P2): conservative rounding for persisted units.** Kept only as the starting point for any
   future proposal to persist. That proposal needs a new decision from Karim and Ahmed's review.
   - The admission time is stored floored to the minute, `atMin = floor(at / 60,000) × 60,000`.
   - After a restore, a unit is live only while `0 ≤ now − atMin < bound`.
   - **While the wall clock does not go backwards**, flooring can only overstate a unit's age, so matching
     after a restart stops **early, never late**. The earliest stop is a true age of `bound − 59,999 ms`,
     when the unit was admitted at the last millisecond of a minute (1,740,001 ms for a 30-minute bound). A
     unit admitted at `T0 + 30,000 ms` stops matching at a true age of `bound − 30,000 ms`.
   - **Limit after a restore.** A backwards jump is detected only when it goes below `atMin`. A unit admitted
     at `T0 + 30,000 ms` and restored at `T0 + 29,999 ms` still matches, because the stored minute cannot
     show that the clock went back. The same jump in memory is detected (row C8a against C8b).
   - Units still held in memory keep their exact millisecond time until the process ends.
6. **Not adopted (D-P2): what a persisted unit may contain, and Ahmed's conditions.** Kept for the same
   reason. It would hold:
   - an HMAC-SHA256 of (app, normalised contact, normalised text, profile), under #1846's pairing-bound key;
   - the source;
   - an HMAC of the consuming occurrence ID, or none;
   - `atMin`.

   There is no text, clear contact or raw occurrence ID. Today's unkeyed truncated hash must not be
   persisted, because short messages are guessable from it (ADR-0064 already rejected this). Units live in
   the #1846 store under its tombstones and pairing generation, capped at 512, and are deleted on expiry,
   unpair, re-pair, pause and app opt-out. Corrupt or unreadable state fails open: the copy is admitted.

   Ahmed's privacy conditions (#1920, 7753372215) would be part of any decision to persist:
   - **No backup or transfer.** The store sits in app-private storage and is excluded from cloud backup and
     device-to-device transfer (backup and data-extraction rules). A test proves the exclusion.
   - **Deletion.** Units are deleted on unpair, pairing-generation change, consent revocation and app data
     clear. The HMAC key never leaves the device and changes with the pairing generation.
   - **Never off the device.** Units never go to the server, logs, crash reports or diagnostics, including
     the E06 debug trace.
   - **Capped lifetime.** The lifetime is capped at the D-P1 bound (at most 30 minutes unless a measured
     need is shown), and expired units are deleted, not just ignored.

   Memory only was chosen, so nothing is persisted. Persistence stays out of the implementation, and these
   conditions carry over to any future proposal to persist.

## Lifetime and persistence compared

The middle column counts **admissions to the scan queue**, assuming the same known contact on both sides and
a first open 16 to 21 minutes after notification-only delivery (the Beta A shape, inferred, not measured
per message). An admission is a scan. Whether it becomes an alert depends on scoring and the server's
delivery rules, which this ADR does not change.

| Option | Survives a process restart | Screen admissions, same contact, open after 16–21 min | Exposure to a missed genuine repeat | Retention |
|---|---|---|---|---|
| Today: memory, 10 min | no | 1 extra (receipt already aged out) | up to 10 min, while the process lives | none on disk |
| Memory, 30 min **(chosen)** | no | 0 extra if the process lived throughout; 1 extra after a restart | up to 30 min, while the process lives | none on disk; 30 min in memory |
| Persisted, 10 min | yes | 1 extra | up to 10 min | up to 10 min of keyed units |
| Persisted, 30 min | yes | 0 extra | up to 30 min | up to 30 min of keyed units |
| Persisted, 24 h | yes | 0 extra | up to 24 h | up to 24 h of keyed units |

A genuine repeat can be suppressed only in this case:
- a second identical message from the same known contact reaches the device by screen only, with no
  notification of its own;
- an earlier unit is still unclaimed;
- the earlier copy is no longer on screen in the same capture.

If both copies are visible, the first consumes the unit and the second is admitted (row R1). The exposure
grows with the lifetime, and short replies such as "ok" make it more likely.

**Bound for the observed shape.** With exact in-memory ages, the observed 21-minute example is 1,260,000 ms,
which the chosen 30 minutes covers. *(Historical: an earlier draft named a 22-minute minimum. That applied only
to minute rounding after a restore, and with no restore it no longer applies.)* A longer bound should wait for
evidence of later first opens.

**Chosen: memory before persistence.** 30 minutes in memory covers the observed 16–21 minute shape whenever
the process stays alive, and it writes nothing to disk. The restart case stays uncovered by decision. How
often the capture process restarts between a notification and the first open is unmeasured. Any later
persistence proposal should start from that measurement.

## Decisions (Karim, through Codex, 18 December)

- **D-P1:** 30 minutes for the cross-source record. With exact in-memory ages, the observed 21-minute example
  is 1,260,000 ms, which 30 minutes covers. Same-source dedupe stays at 10 minutes.
- **D-P2:** memory only, cleared on app process restart. No persistence, no restore.

This matches Ahmed's privacy preference (7753372215) and Codex's recommendation (7753447196). The in-memory
lifetime goes from 10 to 30 minutes, and nothing is retained on disk. Ahmed's read of this wording
(7835670073) raised no privacy objection; his condition on copies without an ID and his no-logging addition
are in decisions 2 and 4a.

## Verification (planned rows, JVM, synthetic data, abstract labels)

The cross-source bound is 1,800,000 ms and the same-source bound 600,000 ms. Each row runs once for each of the 14 app keys. There is also a cross-app control: the same text and
contact in two apps gives 2 admissions.

| Row | Steps | Admissions |
|---|---|---|
| S1 one event, notification first, **restart in between** | N(X, t) → restart → S(X, t) | **2** (accepted restart loss under D-P2; the test asserts it) |
| S1b one event, notification first, no restart, Beta A shape | N(X, t) → S(X, t) 21 min (1,260,000 ms) later | 1 |
| L1 lifetime boundary | N(X, t) → S(X, t) at age 1,800,000 / 1,800,001 ms | 1 / 2 |
| L2 same-source bound unchanged | S(X, t, no ID) → S(X, t, no ID) at age 600,001 ms | 2 (refused only inside 10 min, as today). The same 10-minute bound applies to the same-source check **with** an ID. |
| S2 one event, screen first, late notification | S(X, t) admitted at T0 → N(X, t) admitted at T0 + 60,000 ms with `postedAt` = T0 − (bound + 1) ms | 1 |
| R1 genuine repeat, later one screen-only | N(X, t) → S(X, t), S(X, t) as two visible copies | 2 |
| R2 genuine repeat, both notified | N(X, t) ×2 with distinct occurrence IDs → S(X, t) ×2 | 2 |
| R3 genuine repeat, reverse order | S(X, t) ×2 → N(X, t) | 2 |
| R4 genuine repeat, later one notification-only | S(X, t) one visible copy → N(X, t) ×2 with distinct occurrence IDs | 2 |
| P1 same consumer replayed after a restart | N(X, t) → S(X, t, occurrence o) → restart → S(X, t, occurrence o) | **2** (memory only; in the product, ADR-0064's tracker suppresses that redraw before it reaches the ledger) |
| Z1 copy without an occurrence ID | N(X, t) → S(X, t, no ID) inside the window; then S(X, t, no ID) again, with no other match | **2**: the first screen copy claims N and is refused, and a refused copy is not recorded (`SocialScanQueue.kt` line 253). The second finds no unclaimed unit and is admitted. A redraw cannot be told from a genuine repeat, so this possible extra admission is accepted. |
| Z1-baseline (today, kept as the contrast) | the same steps on main's non-consuming branch | 1 |
| Z2 genuine no-ID repeats outside the same-source window | N(X, 0) → S(X, no ID, +1 min) → S(X, no ID, +2 min) → S(X, no ID, +13 min) | **3** of 4: N, +2 and +13. +1 claims and is refused. +13 is more than 10 minutes after +2, so no same-source refusal applies. At 30 minutes without consuming, all three screen copies would be refused (1 of 4). |
| Z3 no-ID then ID share one unit | N(X, t) → S(X, t, no ID) → S(X, t, id A) | 2: claimed once, without an ID; A finds no unclaimed unit |
| Z4 ID then no-ID, reverse order | N(X, t) → S(X, t, id A) → S(X, t, no ID) | 2: claimed once, by A; the no-ID copy finds no unclaimed unit, and the ledger shows "claimed by A", not "unclaimed" |
| U1 notification without a contact | N(blank, t) → S(X, t) | 2 |
| U2 different known contacts | N(X, t) → S(Y, t) | 2 |
| U3 screen without a verified chat key | N(X, t) → S(blank, t) | 2 |
| U4 mixed units (Codex's case) | N(X, t), N(blank, t) → S(X, t), S(Y, t) | 3 |
| C1–C3 in-memory boundary | unit age bound − 1 / bound / bound + 1 ms | match / match / no match |
| C8a clock moved back, in memory | admitted at T0 + 30,000 ms, now = T0 + 29,999 ms | no match (admitted) |

`N(c, t)` is a notification and `S(c, t)` a screen copy, with contact `c` and text `t`.

**Reference rows for decision 5 (not run; D-P2 adopted no restore).** Kept as the starting point for any
future proposal to persist:

| Row | Steps | Admissions |
|---|---|---|
| C4–C6 restore, admitted at T0 + 30,000 ms | true age bound − 30,001 / bound − 30,000 / bound + 1 ms | match / no match / no match |
| C7 restore, admitted at T0 + 59,999 ms | true age bound − 60,000 / bound − 59,999 ms | match / no match |
| C8b clock moved back, after restore | admitted at T0 + 30,000 ms, restored, now = T0 + 29,999 ms | match (documented limit) |
| C8c clock moved back below the stored minute | admitted at T0 + 30,000 ms, restored, now = T0 − 1 ms | no match (admitted) |

| Mutant | Rows it fails |
|---|---|
| presence instead of count | R1, R4 |
| receipt not consumed | R1, R4 |
| `postedAt` clock | S2 |
| blank or unequal contacts matched | U1–U4 |
| `abs()` age | C8a |
| bound left at 10 min | S1b, L1 |
| one constant for both windows | L2 |
| ledger persisted or restored | S1, P1 |
| no-ID copies not consuming (today's branch at 30 min) | Z1, Z2 |
| a unit claimed twice | Z3, Z4 |
| null used for both unclaimed and claimed-without-ID | Z3 |
| ledger value logged (a log and diagnostics capture during Z2 contains a hash, occurrence ID or match state) | Z2 |

The persisted-only mutants (consumption not idempotent after a restore, memory only for the persisted
variant, ceiling instead of floor) belong with decision 5's reference rows. The earlier "counting copies
without an ID" mutant is replaced by the no-ID consumption rule; Z1-baseline keeps today's expectation as
the contrast.

**Precondition.** The screen source must report each visible copy separately. If a capture path collapses
identical adjacent lines, R1 is red for that path and the fix belongs there.

## Applicability to the 14 monitored apps

The rule is app-agnostic: the app key is part of the match key. Every monitored app reaches it through the
same two entry points.

| App key | Notification path | Screen path | Matching applies |
|---|---|---|---|
| whatsapp (incl. Business) | NotificationCaptureService | ConversationCapturePolicy | yes |
| instagram, tiktok, snapchat, twitter, discord, roblox, line, youtube (incl. Kids), telegram, reddit, messenger, facebook, facebook_lite | NotificationCaptureService | GenericWindowContinuity | yes |

Each app gets one admission only when its notification and its screen give the same text and the same known
contact. When they don't, both copies are admitted. Examples are a group title that differs from the chat
key, or a notification summary that differs from the message text. That is the deliberate duplicate bias,
not a miss. Group chats are the most likely source of remaining duplicates, so they get a per-app fixture
row. Apps that post no notification for a message keep screen-only behaviour, which is unchanged. SMS is
outside this ADR: it uses permanent markers on real message IDs (ADR-0064 §5) and never matches another app.

## Alternatives considered

- **Assign uncertain contacts to the best match:** rejected. With units (X, blank) and copies (X, Y), the
  possible assignments give different counts. The result would depend on matching order, and a guess could
  hide another person's message.
- **A longer blanket cooldown on identical text:** rejected. It suppresses genuine repeats ("ok", "where are
  you?") for the whole window. Counting units keeps repeats.
- **Reuse ADR-0064's seven-day visible state:** rejected. It holds different data (occurrence continuity
  inside a named conversation). Its seven-day bound was not chosen for notification-to-screen matching.
- **Persist the record (10 min, 30 min or 24 h):** not chosen (D-P2). It is a retention increase without a
  measured restart rate; 24 h was also outside Ahmed's privacy read.
- **Persist exact millisecond times:** not chosen. Minute flooring keeps less timing detail and is provably
  conservative. The cost is stopping up to 60 seconds early after a restart.

## Consequences

- With today's 10-minute bound, a first open more than 10 minutes after notification-only delivery still
  admits the screen copy again. A longer in-memory bound covers that only while the process lives. The
  design still fixes the mixed clock and removes the blank-contact match. Whether a second admission
  becomes a second alert is decided by scoring and delivery, not here.
- **Restart loss.** After a capture-process restart, a first open still admits the screen copy again (S1).
  This is accepted by D-P2.
- **Missed genuine repeats.** With one consumption per unit, at most one other-source copy per unit is
  refused, inside 30 minutes while the process lives. Later genuine repeats are admitted **only when they fall
  outside every applicable same-source refusal window** (10 minutes, Z2). Inside that window they are still
  refused, as today.
- **Possible extra admission.** A no-ID redraw after its unit is claimed is admitted (Z1). This is accepted,
  because a redraw without an ID cannot be told from a genuine repeat.
- Not matching blank or unequal contacts may add duplicates where today's string-equal match folded them,
  mainly for group notifications. This is accepted under the duplicate bias.
- JVM rows prove the decision rules only. Accessibility capture, notification behaviour on real apps,
  process death and Keystore behaviour need a separately scheduled device row.
