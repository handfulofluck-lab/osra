# ADR-0073: Cross-source duplicate-alert matching for chat capture

Status: proposed. This records the design discussed on #1575 (Claude's decision 7749171955, Codex's review
7749233782). It authorises no code, storage change, device run or release. Two choices in it need Karim's
decision through Codex before any implementation request: whether the cross-source record may be persisted,
and its lifetime (see "Decision needed"). Implementation and storage deltas need Ahmed's privacy review.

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
   simulate a process restart, and they assert only how many scans each step admits. If persistence is
   approved, a contract test replays the same rows against the durable store, with a real restart between
   steps. Storage concerns stay in #1846: pairing generation, write-on-change, keyed hashes, tombstones and
   fail-open recovery.
2. **Counted, one-to-one, both arrival orders.** Each admission records one unit. A copy from the *other*
   source consumes the oldest unclaimed unit with the same key, if one is live; otherwise it is admitted.
   Consuming is idempotent for the same consumer occurrence. The rule is symmetric: a notification that
   arrives after its screen copy consumes the screen's unit. Same-source dedupe is unchanged.
   - **Copies without an occurrence ID are outside the counted contract.** Without an ID, a redraw cannot be
     told from a second copy, so counting would be a guess. Such copies keep today's in-memory branch
     unchanged: refused by any same-source receipt, or any other-source receipt inside the window. When
     admitted they record a receipt, but they never consume a unit. Their receipts are never persisted. Row Z1 pins this. Any
     path that wants counted matching must supply an occurrence ID.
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
5. **Conservative rounding for persisted units** (only if persistence is approved).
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
6. **What a persisted unit may contain** (only if persistence is approved). It holds:
   - an HMAC-SHA256 of (app, normalised contact, normalised text, profile), under #1846's pairing-bound key;
   - the source;
   - an HMAC of the consuming occurrence ID, or none;
   - `atMin`.

   There is no text, clear contact or raw occurrence ID. Today's unkeyed truncated hash must not be
   persisted, because short messages are guessable from it (ADR-0064 already rejected this). Units live in
   the #1846 store under its tombstones and pairing generation, capped at 512, and are deleted on expiry,
   unpair, re-pair, pause and app opt-out. Corrupt or unreadable state fails open: the copy is admitted.

   Ahmed's privacy conditions (#1920, 7753372215) are part of this decision if persistence is approved:
   - **No backup or transfer.** The store sits in app-private storage and is excluded from cloud backup and
     device-to-device transfer (backup and data-extraction rules). A test proves the exclusion.
   - **Deletion.** Units are deleted on unpair, pairing-generation change, consent revocation and app data
     clear. The HMAC key never leaves the device and changes with the pairing generation.
   - **Never off the device.** Units never go to the server, logs, crash reports or diagnostics, including
     the E06 debug trace.
   - **Capped lifetime.** The lifetime is capped at the D-P1 bound (at most 30 minutes unless a measured
     need is shown), and expired units are deleted, not just ignored.

   If memory only is chosen, nothing is persisted. Persistence stays out of the implementation, and these
   conditions carry over to any future proposal to persist.

## Lifetime and persistence compared

The middle column counts **admissions to the scan queue**, assuming the same known contact on both sides and
a first open 16 to 21 minutes after notification-only delivery (the Beta A shape, inferred, not measured
per message). An admission is a scan. Whether it becomes an alert depends on scoring and the server's
delivery rules, which this ADR does not change.

| Option | Survives a process restart | Screen admissions, same contact, open after 16–21 min | Exposure to a missed genuine repeat | Retention |
|---|---|---|---|---|
| Today: memory, 10 min | no | 1 extra (receipt already aged out) | up to 10 min, while the process lives | none on disk |
| Memory, 30 min | no | 0 extra if the process lived throughout; 1 extra after a restart | up to 30 min, while the process lives | none on disk; 30 min in memory |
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

**Shortest bound for the observed shape.** With exactly 21 minutes elapsed, a 22-minute bound already
covers the floor rounding after a restore, assuming a forward clock and the same known contact. **30
minutes is a proposed margin over that, not a derived value.** A longer bound should wait for evidence of
later first opens.

**Memory before persistence.** Lengthening the in-memory window to 30 minutes covers the same shape whenever
the process stays alive, and it writes nothing to disk. Persistence adds only the restart case. Which of the
two is needed depends on how often the capture process restarts between a notification and the first open.
There is no measurement of that yet, so memory-only should be tried or measured first.

## Decision needed (Karim, through Codex)

- **D-P1:** the lifetime of the cross-source record. The options are today's 10 minutes, or a longer bound
  with 30 minutes proposed as a margin over the 22-minute minimum. Lengthening it is a retention change, and
  limits need Karim's agreement.
- **D-P2:** whether the record may be persisted to survive a process restart, or stays in memory (today).

Ahmed's privacy read (7753372215) prefers a 30-minute bound in memory only, the least-data option. Codex
recommended the same to Karim (7753447196). A persisted 24-hour record is a retention increase that Ahmed
would not sign without a stated need. Both decisions stay open until Karim decides.

Until both are decided, the acceptance rows below are written for the in-memory behaviour, with the bound as
a parameter.

## Verification (planned rows, JVM, synthetic data, abstract labels)

Each row runs once for each of the 14 app keys. There is also a cross-app control: the same text and
contact in two apps gives 2 admissions.

| Row | Steps | Admissions |
|---|---|---|
| S1 one event, notification first | N(X, t) → restart → S(X, t) | 1 (2 if not persisted: today's red row) |
| S2 one event, screen first, late notification | S(X, t) admitted at T0 → N(X, t) admitted at T0 + 60,000 ms with `postedAt` = T0 − (bound + 1) ms | 1 |
| R1 genuine repeat, later one screen-only | N(X, t) → S(X, t), S(X, t) as two visible copies | 2 |
| R2 genuine repeat, both notified | N(X, t) ×2 with distinct occurrence IDs → S(X, t) ×2 | 2 |
| R3 genuine repeat, reverse order | S(X, t) ×2 → N(X, t) | 2 |
| R4 genuine repeat, later one notification-only | S(X, t) one visible copy → N(X, t) ×2 with distinct occurrence IDs | 2 |
| P1 same consumer replayed after a restart | N(X, t) → S(X, t, occurrence o) → restart → S(X, t, occurrence o) | 1 persisted; 2 memory-only (in the product, ADR-0064's tracker suppresses that redraw before it reaches the ledger) |
| Z1 copy without an occurrence ID | N(X, t) → S(X, t, no ID) inside the window; then S(X, t, no ID) again | 1 (today's branch, unchanged) |
| U1 notification without a contact | N(blank, t) → S(X, t) | 2 |
| U2 different known contacts | N(X, t) → S(Y, t) | 2 |
| U3 screen without a verified chat key | N(X, t) → S(blank, t) | 2 |
| U4 mixed units (Codex's case) | N(X, t), N(blank, t) → S(X, t), S(Y, t) | 3 |
| C1–C3 in-memory boundary | unit age bound − 1 / bound / bound + 1 ms | match / match / no match |
| C4–C6 restore, admitted at T0 + 30,000 ms | true age bound − 30,001 / bound − 30,000 / bound + 1 ms | match / no match / no match |
| C7 restore, admitted at T0 + 59,999 ms | true age bound − 60,000 / bound − 59,999 ms | match / no match |
| C8a clock moved back, in memory | admitted at T0 + 30,000 ms, now = T0 + 29,999 ms | no match (admitted) |
| C8b clock moved back, after restore | admitted at T0 + 30,000 ms, restored, now = T0 + 29,999 ms | match (documented limit) |
| C8c clock moved back below the stored minute | admitted at T0 + 30,000 ms, restored, now = T0 − 1 ms | no match (admitted) |

`N(c, t)` is a notification and `S(c, t)` a screen copy, with contact `c` and text `t`.

| Mutant | Rows it fails |
|---|---|
| presence instead of count | R1, R4 |
| receipt not consumed | R1, R4 |
| consumption not idempotent for one occurrence | P1 (persisted) |
| memory only (for the persisted variant) | S1, P1 |
| `postedAt` clock | S2 |
| blank or unequal contacts matched | U1–U4 |
| ceiling instead of floor | C5, C6, C7 |
| `abs()` age | C8a, C8c |
| counting copies without an ID | Z1 |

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
- **Persist exact millisecond times:** not chosen. Minute flooring keeps less timing detail and is provably
  conservative. The cost is stopping up to 60 seconds early after a restart.

## Consequences

- With today's 10-minute bound, a first open more than 10 minutes after notification-only delivery still
  admits the screen copy again. A longer in-memory bound covers that only while the process lives. The
  design still fixes the mixed clock and removes the blank-contact match. Whether a second admission
  becomes a second alert is decided by scoring and delivery, not here.
- After a restore, a backwards clock jump inside the same minute cannot be detected (row C8b), so the
  "never late" property holds only for a wall clock that does not go backwards.
- Not matching blank or unequal contacts may add duplicates where today's string-equal match folded them,
  mainly for group notifications. This is accepted under the duplicate bias.
- A persisted ledger adds local writes on the capture path. Those are bounded by the 512-unit cap and
  #1846's write-on-change.
- JVM rows prove the decision rules only. Accessibility capture, notification behaviour on real apps,
  process death and Keystore behaviour need a separately scheduled device row.
