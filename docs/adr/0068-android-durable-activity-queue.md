# ADR-0068: Android durable activity queue and the v2 activity contract

Status: proposed for #1912. The design and review are recorded on the issue: K31-Mac's design and revisions
(`7723732023`, `7724015515`, `7724291395`), Codex's lending rule (`7724133228`) and Claude's conditional
approval (`7724177155`). Revisions 2 and 3 answer Codex's reviews on #1914 (`7724514898`, `7724707867`). This ADR records that approval. It authorises no build, schema change, capability
switch or deployment. Ahmed's privacy review is required before any persistent storage or transport ships.

Revision 4 adds the rulings made on the issue after revision 3 (`7725313900`, `7725969369`) and comes with the server
part (§4 to §7 and the server rows of §9), which is switched off by `ACTIVITY_V2_ENABLED`. The Android part is not
built. Its limits (§1.3 and §1.4) need Karim's agreement first.

## Context

Android site visits and lock periods are lost whenever `POST /v1/devices/{id}/activity` fails
(`FilterVpnService.flushSiteVisits`, `CommandDispatcher.reportLockPeriod`; #1912). Windows already buffers
`url_log` rows and resends them. A plain retry on v1 is unsafe because v1 has no event identity: a reply
lost after the server committed would store the same visit twice, and the usage and web rollups with it.

Forces:

- The server keeps activity timestamps no older than seven days (`ACTIVITY_MAX_AGE_MS`) and no more than
  five minutes ahead (`ACTIVITY_CLOCK_SKEW_MS`).
- Stored host names are personal data. Consent withdrawal, unpairing and the site-names switch must remove
  them. Nothing may reach Android backup or device transfer.
- OSRA's own VPN can stop Android from satisfying a WorkManager network constraint.
- Windows and older Android clients stay on v1 unchanged.

## Decision

### 1. Scope and storage

1. Only `url` (normalised host and blocked flag; never a path, query or full URL) and `lock_period` events
   enter the queue. Live `app_usage` snapshots, calls, SMS and the usage-minutes ledger are unchanged.
2. A new Room table `PendingActivityEventEntity` lives in the existing `familyshield.db`. Its primary key
   is `(enrollmentKey, eventId)`, where `eventId` is a random UUID minted at admission. Insert is IGNORE, so
   a repeated source callback cannot rewrite an event. `LockPeriodTracker` stores the `eventId` with an open
   period, so process death reuses the same identity.
3. Retention is **7 days − 60 s** from `occurredAtMs`. Expiry runs before admission and before every
   flush. A late acknowledgement never extends retention.
4. Capacity is partitioned: **2,000 URL rows** and **500 lock-period rows**. A type at capacity evicts only
   its own oldest row. A row that is **in flight** (submitted and not yet settled) is never evicted; eviction
   takes the oldest row of that type that is not in flight. In-flight markers clear on settlement or
   request failure, and stale markers clear at process start, so the same IDs are replayed safely.

### 2. Draining

1. A flush takes at most 100 rows. Each type first receives `min(50, readyOfType)` slots. Any unused slots
   go to the other type until the batch holds `min(100, totalReady)` rows. **Ready** means not in flight
   and not waiting out a backoff. A deferred row never holds a slot or blocks a later ready row.
2. Rows are taken oldest first within each type.
3. One drain runs per enrollment. Two WorkManager names keep a registered periodic job from blocking an
   immediate flush:
   - The **drain** is one-time unique work, `activity-drain-<enrollment>`, enqueued with
     `APPEND_OR_REPLACE`. A trigger that arrives while a drain runs is chained after it, never run
     beside it and never dropped. Lock admission and the existing 15-second/20-visit site trigger
     enqueue it.
   - The **backstop** is periodic unique work, `activity-drain-periodic-<enrollment>`, every 15 minutes
     with policy KEEP. It does no upload itself. It only enqueues the drain above.
   - The drain body also holds the queue's flush mutex, so two drains can never upload at once even if
     the work chain is bypassed.
   - Workers have no network constraint.
4. Backoff starts at 30 seconds, with at most 8 retries per worker pass.
   - Timeout, cancellation, 408, 429 and 5xx keep the rows and do not count against a row's attempt
     budget.
   - An unexpected whole-batch 400 or 422 counts one attempt against each submitted row. After 8 attempts
     only those rows are dropped, and they are counted as dropped.
   - 401 or 403 pauses sending until the pairing generation changes.
   - 404, or a reply in the legacy shape, pauses the queue. It **never falls back to v1**.
   - 428 purges the queue.
   - "Whole-batch" means a 400 or 422 without per-ID `results`. One that carries `results` is settled by ID.
   - Every status not listed here, and every failure without a status (timeout, DNS, TLS, reset), keeps the rows,
     backs off and counts no attempt. Only the status code is logged.
   - A 2xx reply that does not have the shape of §5 is treated like a legacy reply: the queue pauses.
5. **Expiry is checked again immediately before every send.** This includes each retry after a backoff,
   not only the start of a worker pass. A row past `occurredAtMs + 7d − 60s` at that moment is expired
   and counted, and it is never sent.

### 3. Capability negotiation

The server advertises `activityEventResultsV2: true` in the device rules, and only while its own switch
`ACTIVITY_V2_ENABLED=1` is on. With the switch off, the v2 route answers 404 and stores nothing. The flag is cached per
enrollment and base URL, and cleared on unpair.

- Before the flag is seen, visits and lock periods use v1 as today, without IDs.
- After it is seen, new events go through the queue and v2 only.
- If a later rule set drops the flag, the queue pauses and keeps its rows until they expire.

### 4. The v2 request

`POST /v2/devices/{id}/activity` uses the same authentication as v1: a device token, the device's own row,
and current consent.

The request and reply below form one runnable synthetic pair:
- The server time is `now = 2026-12-15T05:01:00.000Z`.
- The lock-period ID was stored by an earlier request.
- The third URL is one millisecond older than `now − 7d`.

An ID that appears in a reply but was never submitted is a separate negative test (settlement matrix,
fixture 10), not part of this example.

```json
{
  "events": [
    { "eventId": "94017122-4a99-4943-9c59-d58327b63e83", "ts": "2026-12-15T05:00:00.000Z", "type": "url",
      "payload": { "host": "example.com", "blocked": false } },
    { "eventId": "4ef68229-8a67-4e83-af9c-261c54b0de7e", "ts": "2026-12-15T04:40:00.000Z", "type": "lock_period",
      "payload": { "startedAt": "2026-12-15T04:10:00.000Z", "endedAt": "2026-12-15T04:40:00.000Z",
                   "attempts": 2, "mode": "locked" } },
    { "eventId": "0c7d9a52-3b1e-4f6a-9d2c-8e5f4a1b7c30", "ts": "2026-12-08T05:00:59.999Z", "type": "url",
      "payload": { "host": "example.org", "blocked": true } }
  ],
  "counters": { "seq": 17, "droppedUrl": 0, "droppedLock": 0, "expiredUrl": 3, "expiredLock": 0 }
}
```

- `events` holds 0 to 500 items; the client sends at most 100. Every item needs a valid UUID `eventId`, a
  `ts`, a `type` of `url` or `lock_period`, and a `payload`.
  - A `url` payload is exactly `{ host, blocked }`.
  - A `lock_period` payload is `LockPeriodTracker.payload()`: `startedAt`, `endedAt` (null for a period
    still open when it was reported), `attempts` and `mode` (`locked` or `paused_internet`).
  - `ts` is the immutable occurrence time: a site's observation time, or a period's `endedAt` (or its
    report time while it is still open). The phone never rewrites it on retry. A missing or invalid ID rejects the whole
  request with 400 and writes nothing. IDs are never stripped and never downgraded to a legacy append.
- `counters` is optional. When present, `seq` is a positive integer and each count is a non-negative
  integer.
- A request must carry at least one event or a `counters` object. Otherwise it gets 400.

- An `eventId` is converted to lowercase before every comparison and before it is stored, and replies carry the
  lowercase form. The same ID in upper case, in the same or in a later request, is the same event.
- The same `eventId` twice in one request gets 400 and writes nothing.
- A payload that breaks its own rules does not fail the request. That one event is `discarded`/`invalid`, so it
  never costs the other rows an attempt.

### 5. The v2 reply

The reply is 200:

```json
{
  "accepted": 2,
  "results": [
    { "eventId": "94017122-4a99-4943-9c59-d58327b63e83", "outcome": "stored",
      "storedTs": "2026-12-15T05:00:00.000Z" },
    { "eventId": "4ef68229-8a67-4e83-af9c-261c54b0de7e", "outcome": "duplicate",
      "storedTs": "2026-12-15T04:40:00.000Z" },
    { "eventId": "0c7d9a52-3b1e-4f6a-9d2c-8e5f4a1b7c30", "outcome": "discarded", "reason": "stale" }
  ],
  "counters": { "seq": 17, "outcome": "applied" }
}
```

- `outcome` is one of:
  - `stored`: newly committed, with `storedTs` (the stored occurrence time, which equals `ts`).
  - `duplicate`: stored earlier; returns the original `storedTs`.
  - `discarded`: a terminal policy outcome, with a `reason` of `stale`, `future`, `site_disabled`,
    `excluded`, `invalid`, `consent_period_ended` or `service_paused` (#2024) and **no** `storedTs`. A replay of an ID discarded earlier returns
    `discarded` again with its **original** reason, never a new reason and never an invented time.
  - `retry`: a temporary failure for that ID. It leaves no receipt (§6.3), so a later request judges the
    ID afresh.
- `accepted` stays only for log compatibility. The client acts on `results` alone.
- `counters.outcome` is `applied` or `duplicate`. The `counters` object is present exactly when the
  request carried one.

### 6. Server processing order (one transaction)

1. Authenticate, scope to the device's own row, and enforce current consent. All of this happens before
   revealing any stored outcome or writing anything.
2. Insert one `ActivityEventReceipt` per submitted ID that will reach a terminal outcome, with
   `ON CONFLICT DO NOTHING`. The unique key `(deviceId, eventId)` is the **only authority** for "new"
   versus "duplicate". Any lookup made before the insert is an optimisation and decides nothing. When two
   flushes carry the same ID concurrently, exactly one of them inserts the receipt; the other waits on the
   key and then reads it as a replay.
3. A `retry` outcome is decided **before** the receipt insert, and IDs given `retry` are left out of the
   insert. A failure that happens after the insert is never reported per ID. It rolls back the whole
   transaction (step 7). So no terminal receipt can exist for an ID the server did not finish.
4. Replayed IDs return their original outcome: `duplicate` with the original `storedTs`, or `discarded`
   with the original reason. Committed IDs are resolved before any clock rule.
5. New IDs are judged under the current server clock `now` and the current site-name policy. The bound
   is inclusive and applies to the original `ts`, which is **never clamped** in v2:
   - First the settings period, before anything else in the event is looked at. An event may carry `consentPeriod`, the
     reference the phone got with its rules. A reference that is not the current one is `consent_period_ended`.
     Without a reference the event's own `ts` decides, and only when the child had an earlier period.
   - `ts < now − 7d` is `discarded`/`stale` (the same refusal as #1853, not the v1 clamp).
   - `ts > now + 300,000 ms` is `discarded`/`future`. So `ts = now + 5 min` is stored with that exact
     `ts`, and `ts = now + 5 min + 1 ms` is discarded. A phone clock more than 5 minutes fast therefore
     loses its v2 events rather than having them re-dated; v1 clamped them instead.
   - Every other new ID is stored with its original `ts` **only if the current policy allows it**.
     `site_disabled` and `excluded` are terminal discards even when `ts` is in range.
   - A host must already be a bare host name. A value with a scheme, path, query, port, user or space is
     `invalid` and is never cut down to a name. Then the name is lowercased and one trailing dot is removed.
     `unknown` in any spelling is `invalid`.
   - While site names are off, a URL event is `site_disabled` and its host is not looked at.
   - A policy discard keeps no payload. Its receipt records only the outcome and reason.
6. Raw `ActivityEvent` rows and every usage and web rollup are written for newly stored IDs only, on both
   the calendar and no-calendar paths, in the same transaction. The counter batch is applied in the same
   transaction (section 7).
7. Any failure rolls back the whole transaction and the request gets 5xx. The client then retries with
   the same event IDs and the same counter `seq`. The route answers this itself, because the shared error handler
   turns most database errors into 400, which would use up the rows' attempts (§2.4).
8. An ID that has neither a new nor an old receipt lost it to the cleanup between the two statements. It gets
   `retry`.

### 7. Gap counters: one immutable outstanding batch per enrollment

The client keeps four durable counters per enrollment: `droppedUrl`, `droppedLock`, `expiredUrl` and
`expiredLock`.

- Capacity eviction and the poison-row drop in section 2 increment the `dropped*` counters.
- Expiry increments the `expired*` counters.
- Each increment happens in the same Room transaction as the row deletion.
- Purges for consent, unpairing, a 428 reply or site-names-off are **not** gaps and are not counted.
- A server `discarded` outcome is not counted either, because the server already knows about it.

**Minting.** When no batch is outstanding and any counter is above zero, one Room transaction does three
things:

- copies the four counters into a new outstanding batch `(seq = nextSeq, four deltas)`;
- resets the live counters to zero;
- increments `nextSeq`.

`nextSeq` starts at 1 for each new enrollment. It belongs to the enrollment, not to consent. It is never
reset or decreased while the enrollment exists, including when consent is withdrawn and later restored
(see "Enrollment and consent end" below).

**Immutability.** Once minted, the batch is never changed or added to. Drops that accrue while it is
outstanding go to the live counters, and they become the next batch only after this one is acknowledged.
Every retry, including one after a lost reply or a process restart, sends the **same `seq` and the same
deltas**.

**Acknowledgement.** The client deletes the outstanding batch only when the reply's `counters.seq` equals
its outstanding `seq` and `counters.outcome` is `applied` or `duplicate`. Any other reply leaves the batch
outstanding:

- a missing `counters` object;
- a different `seq`;
- a reply to a request from a previous enrollment, which is ignored in full.

**Restart.** The outstanding batch and the live counters are in Room. After process death, the next
request re-sends the outstanding batch unchanged. Process start never mints a new batch while one is
outstanding.

**Server.** The server keeps one `ActivityGapCounter` row per device with:

- `lastSeq`;
- the deltas applied at `lastSeq`;
- cumulative totals of the four counters;
- `updatedAt`.

It handles a batch as follows:

- `seq > lastSeq`: apply the deltas to the totals, set `lastSeq = seq`, and reply `applied`. When
  `seq > lastSeq + 1`, also log `activity_counter_seq_gap`. This is expected after a consent withdrawal
  that purged an outstanding batch, or after a server restore. Applying is better than losing the counts.
- `seq ≤ lastSeq`: apply nothing and reply `duplicate`. When `seq == lastSeq` but the deltas differ from
  the stored ones, also log `activity_counter_delta_mismatch`. That points to a client bug; the batch is
  still never applied twice.

**Concurrency.** Two requests with the same `seq` can arrive together, for example a counters-only retry
racing an event flush. The decision is therefore made by one atomic statement, never read-then-add. Inside
the request's transaction:

1. `INSERT INTO "ActivityGapCounter" ("deviceId", "lastSeq", …) VALUES ($device, 0, …) ON CONFLICT
   ("deviceId") DO NOTHING`. This makes the first-ever creation race-free.
2. `UPDATE "ActivityGapCounter" SET "lastSeq" = $seq, "lastDeltas" = $deltas, "droppedUrl" =
   "droppedUrl" + $du, … WHERE "deviceId" = $device AND "lastSeq" < $seq RETURNING "lastSeq"`.
   - One row returned means `applied`. No row means `duplicate`, and a read of the row then decides the
     mismatch log.
   - Postgres holds the row lock until commit and re-checks `"lastSeq" < $seq` against the committed row
     (READ COMMITTED). The loser of a race sees the winner's `lastSeq` and updates nothing.

How a parent sees a confirmed gap is a separate UI task and is not part of this ADR.

**Only counters remain.** When the queue has no ready rows but a batch is outstanding, or a live counter
is above zero:

- the drain mints a batch if none is outstanding;
- it then sends a **counters-only** request (`"events": []`), at most once per worker pass;
- that request follows the same consent, pairing, capability and backoff rules as an event request;
- if the capability is missing or paused, the batch and the counters wait. They are never sent over v1.

**Enrollment and consent end.**
- Unpairing or re-pairing deletes the old enrollment's outstanding batch and counters with its rows. They
  cannot be attributed to the new device row, so the server is not told. A re-pair creates a new `Device`
  row (#1409).
- Consent withdrawal deletes the outstanding batch and the live counters, but **keeps `nextSeq`**. The
  server refuses all collection after withdrawal.
  - After consent is restored on the same device, the next batch uses the kept `nextSeq`. That is always
    above any `lastSeq` the server holds, because `nextSeq` moved past every batch ever minted. So a fresh
    delta is never mistaken for a duplicate.
  - The reply to the last batch before withdrawal may have been lost after the server applied it. The
    server then holds `lastSeq = n`, and the phone's next batch is `n + 1`, which is applied.
  - The request may instead never have reached the server. The server then holds `lastSeq = n − 1`, and
    `n + 1` is applied with the gap log. The purged batch `n` is lost by design, because withdrawal ends
    collection.
  - If an erasure deleted the server row, it is recreated at `lastSeq = 0`, and the next batch is applied.

### 8. Client settlement

Each flush records `(enrollmentKey, consentEpoch, submittedIds, counterSeq)` before it sends.

- A reply is applied only if that enrollment and epoch are still current. A purge always takes precedence
  over a reply.
- Results are grouped by `eventId`. Identical results for the same ID count once. Conflicting results for
  the same ID, such as `stored` plus `retry`, leave that ID queued, with no first-wins or last-wins rule.
- The client deletes only rows in `submittedIds ∩ unambiguousTerminalIds ∩ currentEnrollmentIds`. Terminal
  means `stored`, `duplicate` or `discarded`.
- A row is never deleted because of its position or the accepted count. A row admitted during a request
  is never deleted.

### 9. Deduplication records: retention and cleanup

| Record | Where | Holds | Kept for | Removed by |
|---|---|---|---|---|
| `ActivityEventReceipt` | server | `deviceId`, `eventId`, outcome, discard reason, `storedTs` (stored only), `createdAt` (no payload) | **8 days** from `createdAt` | an hourly job, in batches; deleting the device or erasing the child |
| `ActivityGapCounter` | server | one row per device: `lastSeq`, last deltas, totals, `updatedAt` | the life of the device row | deleting the device or erasing the child |
| Queue rows | phone | event and minimal payload | **7 days − 60 s** from `occurredAtMs` | settlement, expiry, eviction or purge |
| Outstanding counter batch | phone | `seq` and four deltas | until it is acknowledged | acknowledgement, unpairing or consent withdrawal |
| `nextSeq` | phone | one integer per enrollment | the life of the enrollment | unpairing or re-pairing only (not consent withdrawal) |

Why 8 days is enough. The argument rests on the **server's** clock and the immutable `ts`, so a phone
clock change cannot defeat it:

- A stored event satisfies `ts ≤ S + 5 min`, where `S` is the server time of the receipt (§6.5; `ts` is
  never clamped).
- The receipt lives until at least `S + 8d`. Any replay at server time `R` while it lives returns the
  original outcome.
- A replay at `R > S + 8d` finds no receipt, but its age is `R − ts > 8d − 5 min = 7d 23h 55m`. That is
  more than 7 days, so it is `discarded`/`stale` and never stored a second time.
- This holds whatever the phone's clock does. A rolled-back clock can make the phone keep retrying, but
  each such retry is stale.
- These guarantees cover **stored events and `stale` discards**. A `discarded` decision of any other kind
  is guaranteed only while its receipt lives (8 days). After the receipt expires, a replay is judged
  afresh under the current clock and policy.
  - Example: an event with `ts = S + 8d + 2h` is `future` at `S`. A replay at `S + 8d + 3h`, after
    cleanup, is in range and can be stored.
  - The same applies when the site-name policy changes. That is a first store, never a second, because
    nothing was stored the first time.
- For a phone with a steady clock, the window is also comfortable. Its last send is by
  `occurredAt + 7d − 60s`, which is at most about `S + 7d` (with `S ≥` the real occurrence time). That
  leaves about a day of margin on the 8-day receipt.

The counter receipt needs no time bound. There is one row per device, and the phone never has more than
one outstanding batch.

### 10. Privacy

- Host names are kept on the phone for at most seven days, only in the app's private Room database.
- `allowBackup="false"`, `data_extraction_rules.xml` and `backup_rules.xml` already exclude every database
  from cloud backup and device transfer (osra-security#8 F1). This change must keep those rules, and a
  test must prove that `familyshield.db` stays excluded.
- When site names are off, URL rows are not admitted, any already queued are purged, and none are sent,
  even before the asynchronous delete finishes. Lock rows stay.
- Consent withdrawal purges both types and the counters, cancels the work, and blocks admission. Old rows
  carry the earlier `consentEpoch`, so a quick withdrawal followed by a re-grant cannot bring them back.

### 11. Before the switch goes on

- The Android part is built and reviewed, and the privacy review of this ADR is done.
- Two conditions of that review, for every server including the test server:
  1. The settings period rule applies to this route (§6.5), because an event may be seven days old and today's consent
     alone is not enough. Done.
  2. A separate security approval of the Android part, with its test rows for a withdrawal and for a new pairing. Open.
- `/v2/devices/*/activity` is added to the device hostname (`infra/terraform/env/device_host.tf`), or the phone sends
  it to the main hostname. The device hostname answers 404 to routes it does not know, and a 404 pauses the queue.

## Alternatives considered

- **Add optional IDs to v1.** Rejected because an old or rolled-back server silently drops unknown
  fields. A retry would then append a duplicate.
- **Reuse the usage-minutes outbox or the scan queue.** Rejected because their retention, consent and
  bounds differ. The scan queue has no row cap and no "clear this enrollment" operation.
- **One global 2,500-row cap with oldest-first eviction.** Rejected because a burst of one type would evict
  the other type's history.
- **A fixed 50/50 drain without lending.** Rejected because it wastes slots when one type is nearly empty
  (99 visits and 1 lock would need two requests).
- **Counter deltas without a sequence number.** Rejected because a lost reply would either double-count
  the gap or lose it.
- **Adding new drops to the outstanding batch on retry.** Rejected because the server could not tell a
  retry from a new batch.
- **Deduplicating on a column of `ActivityEvent`.** Rejected because raw rows are removed by retention and
  erasure on their own schedules. A separate receipt has its own bound and no payload.

## Consequences

- Android visits and lock periods survive an outage only while two conditions hold:
  - each event is younger than `7d − 60s` on the phone's clock when it is finally sent, and the server
    still sees it as no more than 7 days old and no more than 5 minutes in the future;
  - at most 2,000 URL rows and at most 500 lock rows are queued at once.

  Anything beyond those limits is expired, evicted or discarded. The phone counts expiry and eviction as a
  gap and reports it. The server knows its own `stale` and `future` discards.
- The server gains two tables, an hourly cleanup job and a v2 route. Windows and older Android clients
  stay on v1 with its existing non-idempotent retry.
- No double-store residual remains. Revision 1 accepted one for clock rollback, but §9 now shows a replay
  after receipt expiry is always stale. The cost is that a phone clock more than 5 minutes fast loses its
  v2 events (`future`) instead of having them re-dated.
- No production cutover may count on Android activity surviving a fence until both sides are live.

## Evidence required (fixtures)

Android, JVM and Room:

1. Every ready-count pair from 0 to 100 for each type follows the lending rule. A deferred row is skipped
   and does not hold a slot.
2. A URL flood at capacity keeps the lock rows, and a lock flood keeps the URL rows. Both still hold after
   the process is recreated at capacity.
3. **Eviction at capacity skips in-flight rows.** A row submitted and then stored by the server is
   neither evicted nor counted as dropped.
4. **The acknowledgement is lost while new drops accrue.** Batch `seq = n` is outstanding and its reply is
   lost. Then 5 more URL rows are evicted and 2 lock rows expire.
   - The retry sends `seq = n` with the original deltas.
   - The live counters show 5 and 2.
   - After the acknowledgement, batch `n + 1` carries exactly 5 and 2.
5. **The same sequence is sent twice.** Two requests carry `seq = n` with the same deltas: the first
   replies `applied` and the second `duplicate`, and the totals rise once.
   - A mutant that applies on `duplicate` fails.
   - A mutant that mints a new `seq` on retry fails.
6. **The process restarts with a batch outstanding.** It re-sends the same batch and mints none.
7. **A reply from the previous enrollment** acknowledging `seq = n` leaves the new enrollment's batch and
   rows untouched.
8. **Counters-only.**
   - An empty queue with a nonzero counter sends `"events": []` with the batch.
   - With the capability missing, nothing is sent and nothing is lost.
9. Consent withdrawal and re-pairing delete the rows, the counters and the outstanding batch. A purge
   increments no counter.
10. The settlement matrix in `7724015515` §2 rows 1 to 6.
11. The backup rules are unchanged, and `familyshield.db` is excluded from both backup formats and from
    device transfer.

Server contract:

12. v1 with no IDs keeps its counts and rows unchanged, including the Windows case.
13. Two concurrent v2 requests with the same `eventId` produce one raw row, one set of rollups, one
    `stored` and one `duplicate`.
14. A transaction interrupted after the receipt insert and before the rollups leaves no receipt, no raw
    row and no counter change. The retry then stores everything once.
15. Counter rules:
    - `seq ≤ lastSeq` replies `duplicate` with no change;
    - `seq == lastSeq` with different deltas logs the mismatch and applies nothing;
    - `seq > lastSeq + 1` applies and logs the gap.
16. A receipt kept 8 days answers a replay at 7 days 23 hours. A replay after the receipt has expired is
    `discarded`/`stale`.
17. A missing or invalid `eventId`, or a body with no events and no counters, gets 400 and writes nothing.

Added in revision 2:

18. **Timestamp bounds.** For each case the receipt and the raw row must match:
    - `ts = now + 5 min` is stored with exactly that `ts`;
    - `ts = now + 5 min + 1 ms` is `discarded`/`future`;
    - `ts = now − 7d` is stored;
    - `ts = now − 7d − 1 ms` is `stale`.
    A mutant that clamps fails.
19. **Expiry checked again before a send.** A row that expires during a backoff is not sent on the retry.
    It is counted as expired. A mutant that checks only at the start of a worker pass fails.
20. **Replay of a discarded ID.**
    - While the receipt lives, the reply is `discarded` with the original reason and no `storedTs`, even
      after the site-name policy has changed.
    - After the receipt expires, the replay is judged under the current clock and policy. A `future`
      discard whose `ts` is now in range is stored once.
    - A `stale` discard stays `stale`.
21. **A `retry` leaves no receipt.** The same ID in a later request is judged afresh and can be stored.
    A transaction failure after the receipt insert leaves no receipt.
22. **Concurrent counters.** Two to eight parallel counters-only requests with the same `seq` against
    both a missing and an existing `ActivityGapCounter` row: exactly one `applied`, and the totals rise
    once. A read-then-add mutant fails.
23. **Sequence across consent.**
    - With `lastSeq = 2` on the server and a re-grant on the phone, the next batch is `3` (never `1`), and
      it is applied.
    - Variant: the reply to batch `2` was lost before the withdrawal. Batch `3` is applied, and the
      purged batch is not re-sent.
    - Variant: the request for batch `2` never arrived. Batch `3` is applied with the gap log.
24. **WorkManager.**
    - With the periodic backstop registered and idle, an immediate trigger still runs a drain at once.
    - Triggers fired while a drain runs are chained, never run in parallel; the mutex proves this.
    - A trigger fired during a drain's last check is not lost.
