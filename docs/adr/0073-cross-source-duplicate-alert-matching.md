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
- Receipts are kept for `DEDUPE_WINDOW_MS` = 10 minutes, measured with `abs(now − at)`, with at most 512
  hashes.
- Since #1453, a copy from the other source consumes one unclaimed receipt one-to-one, so a genuine repeat
  with the same text is still admitted.

In Beta A, two messages arrived by notification only. The child opened the chat 16 to 21 minutes later, and
the parent got a second alert for each message. The receipts had already been pruned. They would also have
been lost on any process restart. There is a second clock problem: notification rows use `postedAt` as their
time while screen rows use capture time, so a late or reposted notification can fall outside the window even
when the screen copy appears a minute later.

Two related things are **not** this ADR:

- Suppressing a redraw when an unchanged chat is reopened is ADR-0064's visible-state store. #1804 built it,
  and #1846 is hardening its storage. That row stays separate.
- The scorer labelling operator notices as hate speech (#1575 ask 1) and the rule for messages older than
  pairing after a reinstall (ask 2) are separate decisions.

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
3. **Attribution: match only on a known, equal contact.**
   - A unit can be consumed only if both sides carry the same non-blank normalised contact, plus the same
     app, profile and normalised text.
   - A blank contact never matches across sources. That covers notifications without a usable contact and
     screens without a verified chat key.
   - Different known contacts never match.
   - So an uncertain case is admitted (a possible duplicate), and the result never depends on which of
     several possible assignments is chosen.
   - Cross-app copies never match, because the app is part of the key. An SMS copy and a WhatsApp copy are
     two alerts; folding those is sender-mute's job.
4. **One clock.** Both sources age by their **admission time** on the device's wall clock. `postedAt` is
   never used for matching.
   - In memory, ages are exact milliseconds. A unit is live while `0 ≤ now − at ≤ bound`, which keeps
     today's inclusive boundary and its 599,999 / 600,000 / 600,001 ms rows.
   - If the wall clock goes backwards (`now < at`), the unit is treated as expired and the copy is admitted.
5. **Conservative rounding for persisted units** (only if persistence is approved).
   - The admission time is stored floored to the minute, `atMin = floor(at / 60,000) × 60,000`.
   - After a restore, a unit is live only while `0 ≤ now − atMin < bound`.
   - Because flooring can only overstate a unit's age, matching after a restart stops **early, never late**.
     The earliest stop is a true age of `bound − 59,999 ms`, when the unit was admitted at the last
     millisecond of a minute. A unit admitted at `T0 + 30,000 ms` stops matching at a true age of
     `bound − 30,000 ms`.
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

## Lifetime and persistence compared

| Option | Survives a process restart | Beta A first open after 16–21 min | Exposure to a missed genuine repeat | New on-device retention |
|---|---|---|---|---|
| Today: memory, 10 min | no | second alert | up to 10 min, while the process lives | none |
| Persisted, 10 min | yes | second alert | up to 10 min | up to 10 min of keyed units |
| Persisted, 30 min | yes | **one alert** (about 9 min margin) | up to 30 min | up to 30 min of keyed units |
| Persisted, 24 h | yes | one alert | up to 24 h | up to 24 h of keyed units |

A genuine repeat can be suppressed only in this case:
- a second identical message from the same known contact reaches the device by screen only, with no
  notification of its own;
- an earlier unit is still unclaimed;
- the earlier copy is no longer on screen in the same capture.

If both copies are visible, the first consumes the unit and the second is admitted (row R1). The exposure
grows with the lifetime, and short replies such as "ok" make it more likely.

**Shortest workable lifetime: persisted, 30 minutes.** It is the smallest round bound above the only
measured delay (21 minutes). A longer bound should wait for evidence of later first opens. Persistence alone
at 10 minutes fixes restart duplicates but not the Beta A case.

## Decision needed (Karim, through Codex)

- **D-P1:** whether the cross-source ledger may be persisted at all (today it is memory only).
- **D-P2:** its lifetime. The proposal is 30 minutes. Lengthening the current 10 minutes is a retention
  change, and limits need Karim's agreement.

Until both are decided, the acceptance rows below are written for the in-memory behaviour, with the bound as
a parameter.

## Verification (planned rows, JVM, synthetic data, abstract labels)

Each row runs once for each of the 14 app keys. There is also a cross-app control: the same text and
contact in two apps gives 2 admissions.

| Row | Steps | Admissions |
|---|---|---|
| S1 one event, notification first | N(X, t) → restart → S(X, t) | 1 (2 if not persisted: today's red row) |
| S2 one event, screen first, late notification | S(X, t) → N(X, t) with an older `postedAt` | 1 |
| R1 genuine repeat, one notified | N(X, t) → S(X, t), S(X, t) as two visible copies | 2 |
| R2 genuine repeat, both notified | N(X, t) ×2 with distinct occurrence IDs → S(X, t) ×2 | 2 |
| R3 genuine repeat, reverse order | S(X, t) ×2 → N(X, t) | 2 |
| U1 notification without a contact | N(blank, t) → S(X, t) | 2 |
| U2 different known contacts | N(X, t) → S(Y, t) | 2 |
| U3 screen without a verified chat key | N(X, t) → S(blank, t) | 2 |
| U4 mixed units (Codex's case) | N(X, t), N(blank, t) → S(X, t), S(Y, t) | 3 |
| C1–C3 in-memory boundary | unit age bound − 1 / bound / bound + 1 ms | match / match / no match |
| C4–C6 restore, admitted at T0 + 30,000 ms | true age bound − 30,001 / bound − 30,000 / bound + 1 ms | match / no match / no match |
| C7 restore, admitted at T0 + 59,999 ms | true age bound − 60,000 / bound − 59,999 ms | match / no match |
| C8 clock moved back | `now < at` | no match (admitted) |

`N(c, t)` is a notification and `S(c, t)` a screen copy, with contact `c` and text `t`.

| Mutant | Rows it fails |
|---|---|
| presence instead of count | R1 |
| receipt not consumed | R1 |
| memory only (for the persisted variant) | S1 |
| `postedAt` clock | S2 |
| blank or unequal contacts matched | U1–U4 |
| ceiling instead of floor | C5, C7 |
| `abs()` age | C8 |

**Precondition.** The screen source must report each visible copy separately. If a capture path collapses
identical adjacent lines, R1 is red for that path and the fix belongs there.

## Applicability to the 14 monitored apps

The rule is app-agnostic: the app key is part of the match key. Every monitored app reaches it through the
same two entry points.

| App key | Notification path | Screen path | Matching applies |
|---|---|---|---|
| whatsapp (incl. Business) | NotificationCaptureService | ConversationCapturePolicy | yes |
| instagram, tiktok, snapchat, twitter, discord, roblox, line, youtube (incl. Kids), telegram, reddit, messenger, facebook, facebook_lite | NotificationCaptureService | GenericWindowContinuity | yes |

Each app gets one alert only when its notification and its screen give the same text and the same known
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

- If persistence is not approved, the Beta A case and the restart case keep producing a second alert. The
  design still fixes the mixed clock and removes the blank-contact match.
- Not matching blank or unequal contacts may add duplicates where today's string-equal match folded them,
  mainly for group notifications. This is accepted under the duplicate bias.
- A persisted ledger adds local writes on the capture path. Those are bounded by the 512-unit cap and
  #1846's write-on-change.
- JVM rows prove the decision rules only. Accessibility capture, notification behaviour on real apps,
  process death and Keystore behaviour need a separately scheduled device row.
