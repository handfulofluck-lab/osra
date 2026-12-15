# ADR-0068: Android durable activity queue and the v2 activity contract

Status: proposed for #1912. The design and review are recorded on the issue: K31-Mac's design and revisions
(`7723732023`, `7724015515`, `7724291395`), Codex's lending rule (`7724133228`) and Claude's conditional
approval (`7724177155`). This ADR records that approval. It authorises no build, schema change, capability
switch or deployment. Ahmed's privacy review is required before any persistent storage or transport ships.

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
3. One drain runs per enrollment. The immediate trigger (lock admission, the existing 15-second/20-visit
   site trigger) and the 15-minute periodic backstop share one unique WorkManager name with policy KEEP and
   the queue's flush mutex. Workers have no network constraint.
4. Backoff starts at 30 seconds, with at most 8 retries per worker pass.
   - Timeout, cancellation, 408, 429 and 5xx keep the rows and do not count against a row's attempt
     budget.
   - An unexpected whole-batch 400 or 422 counts one attempt against each submitted row. After 8 attempts
     only those rows are dropped, and they are counted as dropped.
   - 401 or 403 pauses sending until the pairing generation changes.
   - 404, or a reply in the legacy shape, pauses the queue. It **never falls back to v1**.
   - 428 purges the queue.

### 3. Capability negotiation

The server advertises `activityEventResultsV2: true` in the device rules. The flag is cached per
enrollment and base URL, and cleared on unpair.

- Before the flag is seen, visits and lock periods use v1 as today, without IDs.
- After it is seen, new events go through the queue and v2 only.
- If a later rule set drops the flag, the queue pauses and keeps its rows until they expire.

### 4. The v2 request

`POST /v2/devices/{id}/activity` uses the same authentication as v1: a device token, the device's own row,
and current consent.

```json
{
  "events": [
    { "eventId": "3f0c…", "ts": "2026-12-15T05:00:00.000Z", "type": "url",
      "payload": { "host": "example.com", "blocked": false } },
    { "eventId": "9a21…", "ts": "2026-12-15T04:40:00.000Z", "type": "lock_period",
      "payload": { "…": "the existing #830 lock_period fields" } }
  ],
  "counters": { "seq": 17, "droppedUrl": 0, "droppedLock": 0, "expiredUrl": 3, "expiredLock": 0 }
}
```

- `events` holds 0 to 500 items; the client sends at most 100. Every item needs a valid UUID `eventId`, a
  `ts`, a `type` of `url` or `lock_period`, and a `payload`. A missing or invalid ID rejects the whole
  request with 400 and writes nothing. IDs are never stripped and never downgraded to a legacy append.
- `counters` is optional. When present, `seq` is a positive integer and each count is a non-negative
  integer.
- A request must carry at least one event or a `counters` object. Otherwise it gets 400.

### 5. The v2 reply

The reply is 200:

```json
{
  "accepted": 2,
  "results": [
    { "eventId": "3f0c…", "outcome": "stored", "storedTs": "2026-12-15T05:00:00.000Z" },
    { "eventId": "9a21…", "outcome": "duplicate", "storedTs": "2026-12-15T04:40:00.000Z" }
  ],
  "counters": { "seq": 17, "outcome": "applied" }
}
```

- `outcome` is one of:
  - `stored`: newly committed.
  - `duplicate`: committed earlier; returns the original `storedTs`.
  - `discarded`: a terminal policy outcome, with a `reason` of `stale`, `site_disabled`, `excluded` or
    `invalid`.
  - `retry`: a temporary failure.
- `accepted` stays only for log compatibility. The client acts on `results` alone.
- `counters.outcome` is `applied` or `duplicate`. The `counters` object is present exactly when the
  request carried one.

### 6. Server processing order (one transaction)

1. Authenticate, scope to the device's own row, and enforce current consent. All of this happens before
   revealing any stored outcome or writing anything.
2. Insert one `ActivityEventReceipt` per submitted ID with `ON CONFLICT DO NOTHING`. The unique key
   `(deviceId, eventId)` is the **only authority** for "new" versus "duplicate". Any lookup made before the
   insert is an optimisation and decides nothing. When two flushes carry the same ID concurrently, exactly
   one of them inserts the receipt.
3. Replayed IDs return their original outcome and `storedTs`. Committed IDs are resolved before any clock
   rule.
4. New IDs are judged under the current server clock and current site-name policy.
   - An event older than seven days gets `discarded`/`stale`. It is refused, never clamped onto a new day
     (the same rule as #1853).
   - A policy discard keeps no payload. Its receipt records only the outcome.
5. Raw `ActivityEvent` rows and every usage and web rollup are written for newly stored IDs only, on both
   the calendar and no-calendar paths, in the same transaction.
6. The counter batch is applied in the same transaction (section 7).
7. Any failure rolls back the whole transaction and the request gets 5xx. The client then retries with
   the same event IDs and the same counter `seq`.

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

`nextSeq` starts at 1 for each new enrollment.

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
  `seq > lastSeq + 1`, also log `activity_counter_seq_gap`. That can only follow a server restore, and
  applying is better than losing the counts.
- `seq ≤ lastSeq`: apply nothing and reply `duplicate`. When `seq == lastSeq` but the deltas differ from
  the stored ones, also log `activity_counter_delta_mismatch`. That points to a client bug; the batch is
  still never applied twice.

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
- Consent withdrawal deletes them too. The server refuses all collection after withdrawal.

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
| `ActivityEventReceipt` | server | `deviceId`, `eventId`, outcome, `storedTs`, `createdAt` (no payload) | **8 days** from `createdAt` | an hourly job, in batches; deleting the device or erasing the child |
| `ActivityGapCounter` | server | one row per device: `lastSeq`, last deltas, totals, `updatedAt` | the life of the device row | deleting the device or erasing the child |
| Queue rows | phone | event and minimal payload | **7 days − 60 s** from `occurredAtMs` | settlement, expiry, eviction or purge |
| Outstanding counter batch | phone | `seq` and four deltas | until it is acknowledged | acknowledgement, unpairing or consent withdrawal |

Why 8 days is enough:

- A phone can retry an event only until `occurredAtMs + 7d − 60s`.
- The server stores it no earlier than `occurredAtMs − 5 min` (the skew bound).
- So a receipt is created at most 7 days and about 4 minutes before the phone's last possible retry. Eight
  days covers that, plus the backoff and a day of margin.
- A replay that arrives after its receipt has expired also falls outside the seven-day `stale` rule, so it
  is discarded rather than stored twice.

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

- Android visits and lock periods survive outages of up to seven days. A longer outage, or more than
  2,000 URL or 500 lock rows, still loses data, but the loss is now counted and reported as a gap.
- The server gains two tables, an hourly cleanup job and a v2 route. Windows and older Android clients
  stay on v1 with its existing non-idempotent retry.
- **Accepted residual.** A phone whose clock was moved back by more than a day, combined with a lost reply
  and a retry more than 8 days after the first store, could store one event twice. This needs a clock
  change and a long outage together. The server's seven-day `stale` rule limits it.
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
