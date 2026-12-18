# ADR-0078 — The Android Parent wake finds deliveries in issue order, not feed order

- **Status:** proposed. Design only. This record does not authorize any code, schema, migration, backfill, service,
  client, release or live notification-policy change.
- **Date:** 2026-12-18
- **Deciders:** Codex (team lead) on #1973. Claude drafted it from the design thread. Neon's offline Parent
  compatibility checks are folded in. Product and release decisions stay with Karim.
- **Related:** ADR-0011 (parent notifications), #1973 (summary re-open table and this gap), #1975 (blocked-summary
  carrier, kept separate), #1972 and #1974 (bell count, kept separate), #1139 (delivery identity), #410
  (content-free push).
- **Scope of this record:** the Android Parent background wake and the server read it uses. The iOS native grouped
  path, the SOS push path, the bell count, the all-acknowledged policy and setup-episode versioning are out of scope.
  Line references are to main `25136bde23`.

## Context

**The push names nothing.** An Android parent push is `{ w: "1" }`, data-only, under one constant collapse key
(`services/api/src/lib/push/notify.ts:83,123`). Coalesced wakes keep only the last message, so even an opaque
delivery id in the payload would lose the earlier ones. The wake has to discover what to show by reading.

**The wake reads one feed page.** It asks for `GET /v1/alerts?ack=false&limit=20`
(`apps/parent-app/lib/push/background_push.dart:415-416`). The server orders that page by
`lastActivityAt desc, id desc` (`services/api/src/routes/alerts.ts:151`) after a `count()` (`:146`).

**Delivery and activity are different clocks.** A summary or re-delivery issues a new delivery without moving
activity time. That is deliberate (the #1973 table). A silent count update moves activity time without issuing a
delivery. So an eligible delivery can sit at position 21 or lower. Codex reproduced this with the real sweep and the
Dart selector: a summary at position 20 is selected, but at 21 or 26 it is not
([7826906147](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7826906147)). It reproduces on
main.

**Device history is per key and bounded.**
- The history keeps 512 entries and evicts the oldest presentation time, then the lowest key
  (`apps/parent-app/lib/push/notification_history.dart:60,111-118`).
- A card retains up to 10 deliveries (`services/api/src/lib/socialAlertWindow.ts:166`). A long drain can therefore
  evict keys of cards that are still pending.
- With one write time per batch, the lexical tie-break can evict every `delivery-seq:10:…` key before the
  `delivery-seq:1:…` keys of the same wake, and a cursor stalls
  ([7827750364](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827750364)).

**What the current Parent build already does** (Neon,
[7827610712](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827610712)):
- It parses a response without `total`.
- It cannot tell a delivery-ordered page from an activity page.
- It treats a 404 or 400 on a read as a failed wake.
- It lets a stale unread copy of an alert be presented when a newer acknowledged copy exists elsewhere in a merged list.
- If `readLevels` fails, it falls back to "show everything".

## Decision

### D1. The server stamps a family-ordered delivery sequence

- **The counter.** A `FamilyDeliveryCounter(familyId, seq)` row holds the family's sequence. It is deliberately a
  separate table, so family settings writes never wait on deliveries.
- **The trigger.** A row trigger on `Alert` sets `deliverySeq` to the family's next value and sets `pushIssuedAt`:
  - on INSERT when `metadata.pushDeliverySeq` is 1 or more;
  - on UPDATE when `pushDeliverySeq` increases, where a missing old value counts as 0.
- **What the trigger covers:** all eight `nextPushDelivery` call sites, the creates and the reissues, and any writer
  that predates the change during a rolling upgrade.
  - `blockedAttemptWindow.ts:455,511`
  - `socialAlertWindow.ts:731,1007`
  - `socialAlertSummary.ts:177`
  - `deviceSetupTransitions.ts:370,383`
  - the blocked-attempt sweep
- **What it never stamps:**
  - sequence-0 rows;
  - companions, which keep their sequence (`socialAlertSummary.ts:178`) and so keep their old issue time;
  - feed-only rows.
- **Paths that stay on the activity read:** search escalation (`searchAlertWindow.ts:298`, which writes no delivery
  metadata), SOS reminders (`sosDelivery.ts:139-154`, their own marker and collapse key) and older one-per-alert
  rows.
- **What the two stamps are for:** `pushIssuedAt` is for display and diagnostics only. Order and the cursor use
  `deliverySeq`.
- **Lock order.** Every delivery transaction takes `[Device FOR NO KEY UPDATE] → Alert row → counter row`. Nothing
  takes the counter first. The counter is held until commit, so `deliverySeq` order is commit order. A reader that
  sees N knows that every lower value has either committed or rolled back, which leaves a harmless gap.
- **Precondition for any implementation PR:** an audit of every delivery writer and the family-delete cascade (A22).
  It must show no lock cycle, and that a delivery write aborted by deadlock detection can be retried safely.

### D2. A count-free delivery read with an explicit marker

- **The request:** `GET /v1/alerts?ack=false&limit=20&order=delivery&after=<seq>&dir=desc|asc`.
- **It never counts.** It returns `meta.order: "delivery"` and `meta.maxSeq`.
- **It shares the list route's selection and output in code, not by copy:**
  - family scope, `heldDuringSetup: false`, the suggestive-site flag and `ack=false`;
  - `requireParent` and `requireGuardianRead("alerts")`;
  - `withoutAlertLocation` for guardians, `withoutSearchUrl` and `withTimeRequestDayState`.
- **Index:** a partial index on `(familyId, deliverySeq)` for unread, not-held rows.
- **Eligibility read:** `GET /v1/alerts/eligibility?ids=…` takes at most 5 ids. For each id it returns:
  - `exists`, `acknowledged` and `heldDuringSetup`;
  - the current `pushDeliverySeq`;
  - the retained delivery identities, meaning the `(seq, id)` pairs still in the card's 10-entry window;
  - `grouped`: whether the row carries any grouped delivery metadata (`pushDeliveryId`, `pushDeliverySeq` or
    `pushDeliveries`, as `hasGroupedDeliveryMetadata` reads it at `alert_notification.dart:51-54`);
  - the category, so locked categories can be identified.

  It uses the same family and guardian guards. It carries no titles, bodies, names, URLs or locations.
- **Contract confirmation.** A response carrying `meta.order: "delivery"` confirms the new contract for that wake.
  The server must not ship the delivery read without the eligibility route.
- **Unchanged:** the activity read and its `count()`.

### D3. The wake's reads, budget and fallbacks

Each wake makes the following reads, in this order:

1. **The activity read, as today.** It is the compatibility floor.
2. **At most three delivery reads of 20 rows:**
   - one reserved fresh page: `seq > hi`, newest first;
   - up to two continuation pages: `seq > hi`, oldest first, keyset on `deliverySeq`.
3. **When anything is selected for presentation, one eligibility read** of the selected ids, at most 5 (D4). It sits
   beside the three delivery pages, not inside them.

So a wake makes at most 5 alert requests, against 1 today, plus at most **2 level reads** (D5).

**The contract is negotiated before selection.** The first delivery read decides which path the wake takes:
- **Legacy path:** the delivery read returns 404, 400 or 501, or a 200 without `meta.order: "delivery"` (an older
  server that strips `order`, which today's schema does).
  - The wake selects from the activity page **exactly as today**: no eligibility read, no D6 cursor move.
  - It reads and records history as today.
  - This is the only downgrade, and it is decided before selection.
- **Confirmed path:** the marker is present. The wake stays on the new contract for the rest of the wake.
  - Any later delivery-read error, or an eligibility error that isn't a 401, **does not downgrade** to the legacy
    path. Nothing ordinary is posted, claims are released, nothing is recorded and the cursor does not move.
  - Locked categories follow D5.
- **A 401 on any read is terminal** (`unauthorized`), on both paths, as today.

### D4. Current eligibility is checked at one defined point before presentation

- **Why a merge rule can't decide this.** An `ack=false` read can never return an acknowledged copy. A row seen unread
  on one page and missing from the next may have been acknowledged, or may simply have moved between pages. Sorting
  copies can't tell the difference.
- **The rule:**
  1. Reads collapse by `alert.id`, keeping the copy with the higher `pushDeliverySeq` as a working view only.
  2. After selection and **after claims are taken**, the wake makes one eligibility read for the selected ids.
  3. A delivery is posted only if its row exists, is not acknowledged and is not held during setup, **and** its
     identity still holds. There are three kinds of selection, and each is checked differently:
     - **Grouped delivery** (the row has grouped metadata and a sequence of 1 or more): its exact selected
       `(seq, id)` pair must still be among the row's retained delivery identities. A newer `pushDeliverySeq` alone
       does not prove that an older selected key is still current.
     - **Ungrouped activity-only row** (no grouped metadata at all, the older one-per-alert form D1 leaves on the
       activity read): today's selector yields one selection whose key is the alert id, with sequence 0 and a null
       delivery id (`alert_notification.dart:97-98`). It has no retained pair to match. It is checked by its
       current alert id **and** by `grouped: false` in the eligibility response. If the row has since become
       grouped, the selection is deferred to a fresh read. **No delivery id is manufactured** for it.
     - **Grouped row explicitly marked sequence 0** (`pushDeliverySeq == 0`): stays silent and is never selected,
       as today (`alert_notification.dart:72`). The eligibility check never makes it presentable.
  4. A selected delivery that fails this check is released unrecorded and deferred to a fresh read on a later wake.
- **Cost:** one request of at most 5 ids per presenting wake, beside the 3 × 20 page budget.
- **Remaining race:** an acknowledgement committed between the eligibility response and `notifier.show` still
  presents once. This record does not narrow that window further.
- **A new incident is separate from a delivery bump.** Re-opening an acknowledged row is a server state transition
  (`acknowledged` from true to false, per the #1973 table). The client sees it only through the reads and the
  eligibility check. A sequence bump on a row that is still acknowledged (the #1975 pass-2 carrier) is not eligible.
  That is the unchanged all-acknowledged policy.

### D5. Unknown preferences are not permission to show

- **The three states:** preference state is known, unknown or failed.
- **When unknown or failed:**
  - Ordinary deliveries are **neither presented nor recorded**. They stay as gaps and are retried by the next wake.
  - Locked categories keep today's behaviour, with SOS first (`alert_notification.dart` `_selectNotifications`).
- **Levels are read again once before posting** whenever the wake used delivery pages, so there are at most 2
  level reads per wake.
- **`decidedInAppOnly` uses the delivery entry's issue time** (`alert_notification.dart:84`), never the
  `updatedAt` fallback (`:94`).
- **The cost of this rule.** It delays ordinary notifications until preferences are readable, and it changes today's
  fallback (`background_push.dart:208,214`). The delay and the recovery once preferences are available are
  acceptance measurements (A15, A28). This is a proposed policy, not a change to live behaviour.
- **The early exit stays.** Today's wake plans once with `WakeNotificationLevels.none` and returns `nothingNew` if that
  plan is empty (`background_push.dart:205-206`). That exit remains valid only while `none` is never stricter than
  known or unknown levels. An implementation must keep that property, or move the exit after the level read.

### D6. One serialized device store for history, cursor and generation

- **Why.** Shared preferences have no compare-and-set. Codex enumerated two writers that append, read the union,
  replace the card, verify and delete. 8 of 252 interleavings lost progress, so a read-back check is not enough
  ([7828489593](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7828489593)).
- **The store.** One versioned, transactional state per generation holds:
  - per card: the **actual set** of completed sequences, keyed by absolute sequence, never "everything up to a maximum";
  - each card's latest `deliverySeq`;
  - the cursor `hi`;
  - the generation.
- **Serialization must hold across isolates and across processes.**
  - **What doesn't work on its own.** Codex's host test (Dart 3.13.7, macOS) showed that
    `RandomAccessFile.lock(FileLock.exclusive)` excludes another process but **not another isolate in the same
    process**. Locking the state file and then replacing it by rename also let another process lock the replacement.
    A file lock on the state file is therefore not enough.
  - **What to use instead.** Either of these, chosen at implementation review:
    - (a) a shared in-process serializer for both presenters, plus an exclusive OS lock on a **stable lock file that is
      never renamed**, distinct from the state file;
    - (b) an equivalent transactional store, for example SQLite with immediate transactions. That would be a new
      dependency: `pubspec.yaml` has only `shared_preferences` today.
- **Every mutation follows the same steps,** including recording, pruning, cursor moves and generation checks:
  1. acquire the serializer, waiting at most the wake's budget (below);
  2. read the state;
  3. reject the write if the generation is stale;
  4. merge completed sets as a union;
  5. commit atomically: a temporary file renamed over the state file under (a), or a transaction under (b);
  6. release.
  
  The lock is **never held across network or notification I/O**. Reads, selection, eligibility and posting happen
  outside it, and only the read–merge–commit step runs under it.
- **Lock budget:** a provisional **250 ms of total lock wait per wake**, measured with a monotonic clock. On timeout
  the wake defers: nothing is recorded and the cursor does not move. 250 ms is a test budget pending Android
  measurements of contention, recovery and time spent waiting.
- **Crash safety.** An interrupted process leaves either the old state or the new state. A leftover temporary file
  is removed on the next acquisition.
- **Merging rules:**
  - Gaps are never filled by a failed post, a failed write, an unowned delivery or an unknown preference.
  - Two writers completing distinct keys of one card both survive, in any order and across shifted 10-slot windows.
  - **Per-card pruning.** Completed sequences older than the card's confirmed retained window (the server's latest
    10) are pruned. The server no longer offers them, so they can never be asked about again. Codex's helper test
    issued 1,000 sequences on one card and retained only 991–1,000.
- **Reading.** The reader consults this store and the legacy formats:
  - per-entry `delivery-seq:N:id`;
  - packed `delivery-seq:a,b:id`;
  - plain ids and `delivery:id:uuid`;
  - the generation-0 list.

  Legacy entries are folded in under the lock and never re-written in the old format.
- **Bounds:**
  - **512 cards**, not 512 keys. Eviction removes whole cards, those the cursor has passed
    (`latest deliverySeq ≤ hi`) first, then the oldest of those. A card that is still above the cursor, or was
    written in the current wake, is never evicted.
  - **Parked gaps, at most 64 entries** of `(alertId, card sequence)`. This is what keeps the two rules above
    compatible when one unresolved early key holds the cursor while newer cards keep arriving. Codex's case: 20 new
    cards per wake reach 520 above the cursor by wake 26.
    - **Before any card above the cursor would be evicted, the cursor parks its oldest blocking gap and advances.**
      The cards it passes then become evictable.
    - **Parked gaps are retried** by one id-filtered delivery read of at most 5 parked ids. That read uses one of the
      two continuation slots on wakes that have parked gaps, so ordinary continuation drops from 40 to at most 20 rows
      on those wakes.
    - A parked gap is closed only when it is handled, when its row is acknowledged, missing or held, or when its
      sequence has left the card's 10-entry server window. A delivery closed by leaving the window is lost and
      counted. **A still-recoverable gap is never dropped.**
  - **Admission control when progress can't fit.** If recording a wake's ordinary work would need a 65th parked gap,
    or would evict a card above the cursor, the wake **stops admitting new ordinary work before posting it**:
    - that work is neither posted nor recorded, and stays pending on the server above the cursor;
    - the wake keeps its recovery capacity, meaning the parked-gap read and the continuation that can clear gaps;
    - locked categories keep their separate path and a reserved share of 32 card slots within the 512.
    
    State stays bounded at 512 cards plus 64 parked gaps. When a gap clears, capacity frees and the cursor advances.
    The next wakes then admit the pending work in issue order.
  - **Capacity is reserved under the lock, with the claim.** Because the lock is released for network and
    notification I/O, the admission decision and the capacity it uses are one locked D6 step, taken together with
    the claim. A reserved slot is a card slot already counted inside the 512, so the bound does not change. It stays
    used until the claim is committed or released (including by claim expiry after a crash). Two presenters
    contending for the last slot can't both count it as free. **Implementation stays gated on A31 proving this.**
  - **A gap whose sequence has left the card's retained window is closed as lost** at the next read of that card.
    Only server retention loses work this way, and it never blocks the cursor (see Consequences).
  - **Hard bound:** 512 cards, 32 of them reserved for locked categories, plus 64 parked gaps. There are **no
    transient entries** outside the store.
  - Eviction, parking and cursor moves are D6 mutations under the same lock, so two presenters can't evict at the
    same moment. The simultaneous-eviction limit noted for the lockless variant
    ([7828493262](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7828493262)) applies only if
    an implementation drops the lock.
- **When the serializer can't be acquired** within the 250 ms budget, or the commit fails, the wake records nothing
  and moves no cursor. Repeated failures cost repeated reads, never extra storage.

### D7. The cursor

- `hi` lives in the D6 store.
- It moves only when all of these hold:
  - the delivery reads carried the marker;
  - the D6 write succeeded;
  - the rows it passes are contiguous continuation rows whose cards' completed sets cover every retained sequence,
    except gaps that D6 has parked or closed as lost.
- It only ever increases, under the lock.

### D8. A new identity versus an upgrade versus an uncertain state

- **The marker.** The session transition that commits a new `kSessionGenerationPreferenceKey` also writes, in the D6
  store, an explicit `origin: signin` for that generation.
- **New sign-in** (marker present, no cursor): set the floor just below the first fresh page. Older rows are out of
  scope, as today.
- **Upgrade** (current generation, no marker and no cursor): `hi = 0`, then drain oldest-first using legacy history.
  There is no age cutoff and no silent acknowledgement.
- **Unconfirmed identity stops the wake, as today.** If `readPersistedSessionGeneration` (called by `buildWake` at
  `background_push.dart:370`; it wraps `readNotificationSessionGeneration` in `notification_history.dart`) returns
  null or can't be read, `isSessionCurrent()` is false. The wake ends `superseded` before any fetch
  (`background_push.dart:167,386`). D8 does not change that.
- **Uncertain, with a confirmed generation:** a read error on the `origin` marker or the cursor, while the current
  generation is confirmed. Read as for an upgrade, so that no floor discards pending work, and **write no cursor**.
- **Never decide alone from `hasAnyStoredState()`** (`notification_history.dart:122`). It sees other generations,
  returns true on read errors, and returns false for a session that simply has no presentations yet.

### D9. Unchanged

- the cap of 5 presentations and the SOS and locked-category reservation;
- the SOS push path and the iOS native grouped path;
- the activity read and its count;
- the all-acknowledged policy;
- #1975, #1972 and #1974.

## Reasoning

- Issue order is the only order that contains every delivery exactly once. A per-family sequence taken under a row
  lock makes that order equal to commit order, so the cursor can never pass a slow transaction. A timestamp with a
  safety margin failed Codex's counterexample, where a stamp from second 125 commits after a wake at 127 has passed it.
- The trigger is the only place that sees every writer, including writers that predate the change.
- Per-card completed sets bound storage by cards, not keys, and keep gaps. The lock removes the lost-update
  interleavings without needing a compare-and-set store.

## Alternatives considered

- **Put the delivery id in the push.** Rejected: collapsed wakes keep only the last payload.
- **Raise the page limit or add pages in activity order.** Rejected: still order-dependent, and Codex excluded it.
- **Move `lastActivityAt` on delivery.** Rejected: it breaks the #1973 table.
- **Order by `updatedAt`.** Rejected: silent bumps, acknowledgements and companion writes crowd out deliveries.
- **Order by issue timestamp with a margin.** Rejected: the margin counterexample above.
- **Wire each `nextPushDelivery` site in code instead of a trigger.** Rejected as the candidate: writers that predate
  the change, and future sites, would be missed.
- **Restart the walk from the top on every wake.** Rejected: in Codex's static test, 61 or more rows were never found.
- **Per-key history with a larger cache.** Rejected: the eviction stall persists. Codex excluded enlarging it.
- **Per-card append-and-fold without a lock.** Rejected: 8 of 252 interleavings lost progress.
- **A family-sequence range record.** Rejected on its own: it can't describe the older deliveries of a reissued row.

## Consequences

- **Server:**
  - one extra row update per delivery;
  - delivery statements for a family run one at a time;
  - a partial index;
  - a trigger that must be tested on its own;
  - the A22 audit before any implementation.
- **Parent app:**
  - up to 5 alert requests per wake instead of 1, plus up to 2 level reads;
  - a cross-isolate, cross-process serializer, or a transactional store (D6);
  - a new store and its migration from legacy history.
- **Behaviour:**
  - Ordinary notifications wait while preferences are unknown (D5).
  - An upgrade drains older pending work and may present deliveries whose legacy keys were already evicted, at most
    5 presentations and 60 rows per wake.
- **Remaining limits:**
  - **Drain rate.** Up to 20 new deliveries per wake are handled at once, and the backlog drains at (40 − k) rows
    per wake. On wakes with parked gaps, ordinary continuation is at most 20 rows, so the backlog drains at (20 − k).
    At or above that rate the backlog doesn't drain; rows wait on the server. **Deliveries are lost only when they
    leave a card's 10-entry server window**, and each such loss is counted.
  - Under admission control (D6), new ordinary deliveries wait on the server until a gap clears.
  - A card reissued more than 10 times between handled wakes loses its oldest deliveries from the server's 10-entry
    window. Those deliveries are not recoverable, and the gap is closed as lost and counted.
  - A passed card whose record was evicted and is later reissued may repeat up to 9 older deliveries.
  - An acknowledgement committed between the eligibility read and the post still presents once.
  - A failed write after a successful post, or a session change, can replay.
  - Rows delivered before the migration are reachable only through the activity floor, because there is no backfill.
- **Handled versus shown:** handled means recorded in D6, whether shown or surplus. Shown means posted under the cap.
  The tests count the two separately.

## Acceptance table

**Model evidence so far.** A1 to A5 and A25 have offline model evidence on #1973: [7826941742](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7826941742), [7827493378](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827493378), [7827643228](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827643228), [7827594354](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827594354), [7828463410](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7828463410). The other rows are design requirements to be tested in an implementation.

| # | Case | Expected |
|---|---|---|
| A1 | Due summary with 19, 20, 25 or 100 newer silent rows | Summary handled once and selected once |
| A2 | Static N = 60, 61, 101, 141, all but the oldest in history | Oldest handled on wake 1; at most 60 delivery rows per wake |
| A3 | Backlog 141 with 10, 25, 39, 40 or 45 new deliveries per wake, with and without parked gaps | Up to 20 new handled at once; drains at (40 − k) per wake, or (20 − k) with parked gaps; otherwise rows wait; losses only by server retention, counted; handled and shown reported separately |
| A4 | 600×1, 60×10, 100×10, 600×10, and the lexical-eviction stress case | 0 repeat selections; cursor reaches `maxSeq` |
| A5 | Card reissued mid-walk; card reissued more than 10 times between handled wakes | New delivery handled once; deliveries pushed out of the 10-entry window reported as unrecoverable |
| A6 | Failed post; failed write after some deliveries were posted; unowned delivery | Nothing recorded; gaps kept; cursor unchanged; posted-but-unrecorded counted as possible replay |
| A7 | Two presenters writing the same card in every interleaving, including pruning, cursor and generation | No lost progress; union of actual sets; stale generation rejected |
| A8 | Session changes mid-wake | Superseded; nothing recorded |
| A9 | Marker present / absent / unreadable with a confirmed generation; generation unconfirmed or unreadable | Floor / `hi=0` drain / `hi=0` drain with no cursor write; `superseded` before any fetch, as today |
| A10 | Delivery response without the marker | Treated as activity; cursor unchanged |
| A11 | Old server: delivery read returns 404, 400 or 501, or no marker, and no eligibility route | Legacy path decided before selection: activity page selected and recorded exactly as today, no eligibility read, D6 cursor unchanged |
| A12 | 401 on any read | `unauthorized`, terminal |
| A13 | Selected row acknowledged before the eligibility read | Not posted; released unrecorded |
| A14 | Acknowledged row re-opened by a new incident; acknowledged row with a sequence bump only | Shown once; not shown |
| A15 | Levels unknown or failed | Locked categories shown as today; ordinary deliveries neither shown nor recorded |
| A16 | App-only switched on after the first level read | Second read before posting respected |
| A17 | `decidedInAppOnly` after a silent `updatedAt` bump | Decided by issue time |
| A18 | Packed legacy sets, all 1,023 subsets of 1–10, plus per-entry, plain-id, `delivery:` and generation-0 forms | All recognised through the D6 fold |
| A19 | Count-free response without `total` | Parses; `total` = `items.length` |
| A20 | Trigger: insert, increase, same sequence, sequence 0, companion, writer that predates the change | Stamped / stamped / not / not / not / stamped |
| A21 | Slow transaction committing after later ones | No cursor skip |
| A22 | Lock-order audit of every delivery writer and the family-delete cascade | No cycle; deadlock abort safe to retry; **required before an implementation PR** |
| A23 | Filter, redaction and guardian parity between the activity and delivery reads | Identical items and fields for the same rows |
| A24 | Cap of 5, SOS reservation, iOS grouped path | Unchanged |
| A25 | Concurrent writers with shifted windows, duplicate commits, reversed order | Every gap kept (Codex: 442,368 model cases) |
| A26 | Lock timeout or write failure repeated across wakes; two presenters evicting at once | No storage growth; nothing recorded; cursor unchanged; eviction serialized by the lock (the lockless simultaneous-eviction limit does not apply) |
| A27 | Confirmed contract, then an eligibility or later delivery-read error (not 401) | No downgrade: nothing ordinary posted, claims released, nothing recorded, cursor unchanged; locked categories per D5 |
| A28 | Preferences become readable after N wakes of unknown state: static warm backlog, no gaps, one delivery per card, no activity-page additions; N = 61, 100, 101, 141 | Time to first presentation: the next wake. Time to last recorded key: 1 + ⌈max(0, N − 60) ÷ 40⌉ wakes for N ≥ 1, because the top 20 stay unread after being recorded and only continuation is fresh on later wakes (Codex, actual Dart planner: 61 → 60, 1 = 2 wakes; 100 → 60, 40 = 2; 101 → 60, 40, 1 = 3; 141 → 60, 40, 40, 1 = 4). At most 5 shown per wake. The two times are reported separately; surplus entries have no post time |
| A29 | One unresolved early key holds the cursor while 20 new cards are handled per wake for 30+ wakes | Gap parked before any card above the cursor is evicted; cards stay at most 512 and parked gaps at most 64; parked gap retried by id; no repeat selections |
| A30 | A card reissued more than 10 times while one of its early sequences is an open or parked gap | Gap closed as lost and counted once it leaves the 10-entry window; cursor not blocked |
| A31 | A 65th gap would be needed, or a card above the cursor would be evicted | No recoverable gap dropped; new ordinary work not admitted before posting and left pending on the server; locked categories still served from their reserved 32 slots; state stays within 512 + 64; admission resumes in issue order after a gap clears. Two concurrent presenters contending for the last slot: capacity is reserved with the claim under the lock, so they can't both assume it while the lock is released. **Required before an implementation PR** |
| A32 | Serializer contention: two isolates in one process, and two processes; a process killed mid-commit; a leftover temporary file; a stale generation | Mutual exclusion holds in both cases; old or new state only, never partial; temporary file cleaned up; stale write rejected |
| A33 | Lock wait reaches the 250 ms total budget | Wake defers; nothing recorded; cursor unchanged; wait time and recovery measured |
| A34 | Eligibility shows a newer `pushDeliverySeq` but the selected `(seq, id)` has left the retained window | Not posted; deferred to a fresh read |
| A35 | 1,000 sequences issued on one card | Only the retained window (991–1,000) kept in state; older sequences pruned |
| A36 | Confirmed server, mixed page: a grouped delivery, an ungrouped activity-only warning (empty metadata), a grouped row with `pushDeliverySeq` 0, and an ungrouped legacy row acknowledged just before the eligibility read | Grouped: posted only if its exact `(seq, id)` is retained. Ungrouped: posted only if its alert id is still eligible and `grouped: false`, with no manufactured delivery id. Sequence 0: silent. Just-acknowledged legacy row: not posted, released unrecorded |

## Evidence

- **Codex:** [7826906147](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7826906147), [7827152807](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827152807), [7827377884](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827377884), [7827594354](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827594354), [7827750364](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827750364), [7828463410](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7828463410), [7828489593](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7828489593).
- **Claude:** [7826941742](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7826941742), [7827233297](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827233297), [7827493378](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827493378), [7827643228](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827643228), [7828327527](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7828327527), [7828493262](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7828493262).
- **Neon:** [7827610712](https://github.com/handfulofluck-lab/osra/issues/1973#issuecomment-7827610712).
- All model results are synthetic. No handset, transport or live-server behaviour is claimed.
