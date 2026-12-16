# ADR-0074: Recorded usage across devices for Parent reporting

Status: proposed. This records the reporting rule drafted on #1926 (Claude 7759504173). It folds in
Codex's clarifications (7759358820, 7759541306) and K31's traces (7759168423, 7759419617). Codex
approved documenting the design only: this ADR changes no production code, storage, thresholds,
existing assertions or enforcement. Line references are to `c449c603c9`. Codex accepted all seven
design decisions (see Decisions); the status stays proposed until independent review.

## Context

The server keeps two different measurements of a child's day (ADR-0013, Reasoning):

- **Device time** is the device's own total, stored under the reserved app name `*`. The screen-time
  limit is measured in device time: it counts whenever the screen is on, not only in ordinary apps
  (#1442).
- **Attributed app time** is the minutes assigned to individual apps. It comes from telemetry,
  timestamped activity, the nightly rollup and raw `ActivityEvent` payloads. A device can report a
  total it cannot attribute, and an attribution can cover only part of the day.

The Parent readers mix the two in several ways:

1. **One device's total suppresses every other device.** `aggregateUsageRows`
   (`services/api/src/lib/usageModel.ts:646–664`) flattens all devices for a date and returns the
   summed `*` rows whenever any device has one, else the app sum. `screenTimeTodayFromDb` (:536–545)
   does the same. With device A reporting apps 70 and device B a total 15, the day is 15 (#1926).
2. **Today differs from other days in Insights.** Past days take
   `max(rollup, events, reconciled app sum)` (`services/api/src/lib/insightsV2.ts:732–733`). Today,
   with a family calendar, takes the series value (:737, :776). The window total takes
   `max(sum of days, merged app sum)` (:746–748, the maximum at :748).
3. **Rounding at midnight inflates the maxima.** A window that crosses midnight is split by rounding
   the total once and each app separately (`usageModel.ts:388–403`). A complete 10-minute window
   23:55–00:05 with two 5-minute apps stores `*` 5/5 and apps 6/4, and the Insights maxima then
   show 11. Codex checked all 42 partitions of ten minutes in that split: they show between 10 and
   15 (7759358820).
4. **Event-only days must survive.** A day with no rollup row but a raw event has to keep its
   minutes. `services/api/test/insights-v2.test.ts:421–471` pins this: 40 today plus a 30-minute
   event yesterday gives 70, with trend points 30 and 40.
5. **Some sources carry no device.** `ActivityEvent.deviceId` is nullable (`schema.prisma:544`).
   `AppUsageDaily` and `AppUsageLocalDaily` default `deviceId` to the empty string
   (`schema.prisma:556–581`, defaults at :559 and :571), and the nightly rollup maps a null event device to `""`
   (`usageModel.ts:863`). An unidentified source must not become a second device.

The Parent Insights brief (#1058, rules 1–2) already avoids remaining-time and over-limit claims
while coverage and reconciliation are unknown. This ADR defines the number those rules display.

## Decision

### Sources and identity

- Each stored row and each event belongs to the device that sent it, when the device is known.
  Rows whose `deviceId` is `""` or missing, and events whose `deviceId` is null, form **one
  unidentified bucket per child and date**. That bucket is never split, and it is never counted as
  more than one device.
- **Within a source, sum first.** For each `(bucket, app, date)`, the eligible raw `app_usage`
  events (not live heartbeats) are summed. Two separate 15-minute events are 30. This assumes each
  event is stored once. If a device re-posts the same event and it is stored twice, the sum counts
  it twice. Deduplicating a retried event is a precondition at ingest, outside R1–R6, and is not
  verified by this ADR.
- **Across sources, take the larger.** A row's value is `max(telemetryMinutes, activityMinutes)`
  (`usageModel.ts:642`). The bucket's attributed minutes for an `(app, date)` are then the larger of
  that row value and the event sum for the same bucket, app and date. This keeps the same-device
  overlap control: rollup 40 and events summing to 30 for one app on one device and date give
  **40**, while two 15-minute events with no rollup stay **30**.

### R1: one device's day

`V(d, D)` is device *d*'s `*` total for date *D* when it reported one. Otherwise it is the sum of
that device's attributed app minutes for *D*, and the day is marked as an **estimate**. The choice is
made per device, never for the whole child.

### R1a: a different identified device

An event from device B for an app and date is reconciled only against device B's own sources. If B
has no `*` for that date, the event counts towards B's fallback, as an estimate. So rollup 40 on
device A plus an event of 30 for the same app from device B give **70**. Today's readers show 40.
This is decision 3 below.

### R1b: the unidentified bucket

- **With its own total.** If the unidentified bucket has a `*` row for *D*, that total counts once,
  like one device: `V(U, D) = T(U, D)`. This preserves the legacy fallback assertion: an empty-ID
  `*` 55 with apps 40 + 30 gives **55** (`usage-model.test.ts:97–107`), and an empty-ID `*` 55 on
  its own gives **55**.
- **Without a total.** Its attributed minutes count only as an excess over the identified buckets'
  attributed minutes for the same app and date: `max(0, unidentified − identified)` per app. The
  excess is added to the day, as an estimate, **only when no bucket of the child has a `*` total for
  *D***. Otherwise it appears in the app list and does not raise the day. The event-only fallback
  follows from this rule: a date with no rows and an unidentified 30-minute event gives 30. So
  `insights-v2.test.ts:421–471` stays at 70, with trend points 30 and 40.
- **Mixed identity (decision 5).** When the unidentified bucket has a total and any identified
  device has minutes for *D*, whether that device has a total or only apps, the contributions are
  **summed** and the date is marked **mixed identity** (see Markers). Empty-ID `*` 55 plus
  identified `*` 20 gives **75**, as today. Empty-ID `*` 15 plus identified apps 40 (no `*`) gives
  **55**, as an estimate and mixed identity; Home's current child-wide rule shows 15 there. Parent
  never infers two distinct devices from these rows. The comparison with dropping the unidentified
  total is under Alternatives considered.
- **Reversed identity.** An identified `*` 15 with unidentified apps 40 (no `*`) gives **15**: the
  unidentified apps have no total and a total exists, so they stay in the app list only. This cannot
  double-count, but it can undercount a second device without an ID, and the app list (40) then
  exceeds the day (15).

### R2: the child's day

`C(D)` is the sum of `V(d, D)` over identified devices, plus the unidentified bucket's own total
when it has one, or its R1b excess where that applies. It is
called **recorded usage across devices**. It is device time where devices reported a total, and
attributed time elsewhere. It is not elapsed time: two devices used in the same hour both count,
and no deduplication across devices is attempted. Insights reads this one value for every date
(the trend point, the window total and today's ring), and today gets no special case. No maximum
over attributed app sums or event sums can raise it.

### Markers on a day

`C(D)` can carry two markers. They are independent, and one date can carry both.

- **Estimate.** At least one contributing bucket used attributed time instead of a device total:
  an R1 fallback, an R1a event, or an R1b excess. The figure may be low or high, because app
  minutes are not device time.
- **Mixed identity.** The unidentified bucket contributes its own `*` total, and at least one
  identified device contributes any minutes for the same date. This applies when both have totals,
  as well as when the identified device has apps only. The sum may count one device twice
  through an older empty-ID copy, or it may correctly count two devices. Nothing stored tells
  them apart. This is a statement about identity, not about app-based measurement, so it is
  kept apart from **estimate**.

**Where empty-ID totals come from.** K31's source review at `c449c603c9` (#1927 7763707746) covered
the telemetry total writers and ordinary app events. On those paths, no writer produces an
unidentified `*` total:
- Both total writers (`recordUsageTelemetry`, and `recordUsageTelemetryWindows` through
  `buildWindowDailyRows`) take the authenticated device id.
- `rollupDay` writes per-app rows only.
- Telemetry rejects an app named `*`.
- No migration backfills or rewrites `deviceId`.

So on the reviewed paths, mixed identity can arise only from legacy or otherwise unknown stored
rows. The review establishes nothing about how often such rows exist: the clone is shallow before
12 Nov, it covers no direct-SQL or out-of-repo writer, and there was no data access. The
unidentified path that remains is **app rows** only. `rollupDay` writes them when a null-device
event has no family-local day (`usageModel.ts:853–879`). That path falls under R1b "without a
total" and never sets this marker.

**Each surface takes its markers from the minutes it actually includes.** Home never borrows
Insights' markers, and Insights never borrows Home's. Codex's control (#1927 7763577805): take a
stored unidentified total of 15 and an identified event of 40 from a device with no total.
- While no matching stored row exists for that date, the stored-only Home figure is 15, with
  neither marker. Insights includes the event and shows 55, with both markers.
- Once a matching stored row exists for the same date, both durable readers show 55 with both
  markers, and the event counts once.
- The nightly `rollupDay` does not supply that row for a family-local day. Codex ran it unchanged on
  synthetic records at `c449c603c9` (#1927 7763782506): with `usageLocalDay` null it wrote UTC app
  rows, one with an empty ID; with a family-local day it wrote nothing (`usageModel.ts:853–879`,
  `:244–285`). The scheduler works on yesterday UTC (`jobs/usageRollup.ts:37–42`), so it never
  refreshes today's family-local Home. After the family-calendar cutover, the local activity
  writer must supply the row. Where that row never arrives, Home and Insights can stay different.
- Showing Insights' markers next to Home's earlier 15 would suggest that the 15 already includes
  an app estimate.

**Where the markers apply.**
- A date's markers apply to its trend point, to today's ring, and to Home's recorded figure for
  that date.
- A window total (a week, or any range) and its daily average carry a marker when at least one
  of their dates carries it. Codex's control (#1927 7763577805): a 40-minute app-only day
  (estimate only) followed by a 75-minute day from an empty-ID total of 55 plus an identified total
  of 20 (mixed identity only) gives a total of 115 and an average of 57.5 before formatting. Both
  aggregates carry both markers, although neither date carries both.
- The app list carries no marker. It is attributed time by definition (R3).

How Parent shows the markers is decision 4: the first revision uses only the general caveat. Any
later treatment must not suggest two distinct devices, and must not suggest a precise balance
against the limit.

### R3: the window

The window total is the sum of `C(D)`. The average divides by calendar days (ADR-0061). The app list
and category shares are attributed app time. They may add up to more or less than the total, and
that is not an error. Insights labels the total and the app breakdown differently (#1058).

### R4: conservation across dates

Conservation is a property of each source's own allocation, not of the child's day. When a window
crosses midnight, its per-date `*` values add up to that window's `totalMinutes`, because the total
is rounded once (`usageModel.ts:388–393`). Because R1 uses the device total whenever one exists,
rounding the apps separately (:395–403) can no longer move that window's contribution. For a
device with no `*`, the window's per-date fallback still conserves, because each app's split adds
up to that app.

**A split that rounds to zero is not a stored zero.** The splitter omits every zero allocation
(:380–403), so the date that rounds to 0 has no `*` row from that window. The absence of a row is
not evidence that the device was inactive, or that its coverage of that date is complete. R1 then
takes that date's value from any other eligible source for the device, as an estimate. A separate
eligible event on that date is genuine fallback time and counts. It is not treated as a duplicate
of the window, because nothing in the stored rows shows that it overlaps the window. A retried
copy of one event is a different case. It belongs to the ingest deduplication precondition (Sources
and identity), which this ADR does not verify, and not to this rule. See the control rows under Planned verification.

A separate change is recommended but not required by this ADR: apportion each window's apps across
dates jointly, by largest remainder against that date's total, so the app list stops showing 6/4
for a 5/5 split.

### R5: corrections

A late upload can change `C(D)` in either direction. For example, a `*` total arriving after a
device's app rows moves the day from 70 to 15. The correction is applied without a warning. Insights
makes no "time left" or "over by" claim that such a correction could contradict (#1058, rules 1–2).
Home is outside that rule today; see R6.

### R6: Home

`screenTimeTodayFromDb` should use the same per-device function as R1 and R2. Home still has a
separate legacy cache path that takes the larger of the Redis counter and the durable total
(`routes/family.ts:129–150`, #66). This ADR therefore does **not** promise that Home always matches
Insights.

Home also shows a "time left" line computed from its own figure (`homeTimeLeft`,
`apps/parent-app/lib/features/dashboard/home_p07_screen.dart:2146–2179`). Home and the stored-only
series read daily rows, so until a matching stored row exists for the date they can show less than
Insights. The nightly rollup supplies such a row only for UTC-dated events of yesterday UTC; on a
family-local day the local activity writer must supply it, and where it never arrives the views can
stay different (Markers, per-surface derivation). With
the R1a fixture and a 60-minute limit, Insights shows 70 recorded while Home shows 40 and
"20 min left". No Parent surface explains that Insights can include events before Home and the
daily history do. This ADR does not change Home; the time-left line while Home lags Insights is
decision 7 (#1929).

### Not changed

Child enforcement and its clock (#1442, ADR-0061); ingestion and storage; thresholds; the nightly
rollup; existing test assertions.

## Planned verification rows (synthetic data, no implementation in this ADR)

The surfaces are Home's durable fallback (`screenTimeTodayFromDb`), the Insights ring for today, the
Insights trend point for the date, and the Insights seven-day total. Values marked † were measured by
Codex at `c449c603c9` with synthetic storage (#1926, #1927). The others come from reading that code
and have not been run. Under R1–R6, Insights reads `C(D)` from stored rows and raw events. Home's durable fallback and the
stored-only series report (`usageSeriesReport`, `usageModel.ts:698–779`) read daily rows only. They
apply the same per-bucket rule to those rows, and raw events reach them only once a matching
stored row exists: from the nightly rollup for UTC-dated past days, or from the local activity
writer on a family-local day. Until then, they can show less than Insights (the R1a row and the
last row of the legacy table).

### Legacy UTC (family has no calendar); single date is today unless stated

| Fixture | Home | Ring | Trend | 7-day total | R1–R6 |
|---|---:|---:|---:|---:|---:|
| One device: `*` 55, apps 40 + 30 | 55 | 70 | 70 | 70 | **55** |
| Same, with `deviceId` `""` | 55† | 70† | 70† | 70† | **55** |
| Empty-ID `*` 55 only | 55 | 55 | 55 | 55 | 55 |
| Empty-ID `*` 55 + identified `*` 20 | 75† | 75† | 75† | 75† | 75 (decision 5, mixed identity) |
| Empty-ID `*` 15 + identified A apps 40 (no `*`) | 15† | 40† | 40† | 40† | **55** (decision 5, estimate, mixed identity) |
| Identified A `*` 15 + unidentified apps 40 (no `*`) | 15† | 40† | 40† | 40† | **15**, app list 40 |
| Same device: apps 70, then `*` 15 | 15 | 70 | 70 | 70 | **15** |
| A apps 70 (no `*`), B `*` 15 | 15 | 70 | 70 | 70 | **85** (estimate) |
| A `*` 50 + app 50, B app 30 (no `*`) | 50 | 80 | 80 | 80 | **80** (estimate) |
| Both complete: A 50/50, B 30/30 | 80 | 80 | 80 | 80 | 80 |
| Concurrent: A and B each `*` 60 | 120 | 120 | 120 | 120 | 120 |
| Rollup 40 today, unidentified event 30 yesterday (`insights-v2.test.ts:421–471`) | 40 | 40 | 30, 40† | 70† | 70 (30, 40) (estimate) |
| Two unidentified 15-minute events on a past day, no rollup | n/a | n/a | 30 | 30 | 30 (estimate) |
| Same device: rollup 40 + event 30, same app and date | 40 | 40† | 40† | 40† | 40 (estimate) |
| Rollup 40 on A, event 30 from identified B (no `*`), same app | 40 | 40† | 40† | 40† | **70** Insights (R1a), 40 Home and stored series until a matching stored row exists (both estimates) |
| A `*` 50 (no app rows), unidentified event 30 for another app | 50 | 50 | 50 | 50 | 50, app list 30 |
| Control: A `*` 50 + app 50, unidentified event 30 for another app | 50 | 80 | 80 | 80 | **50**, app list 80 |
| A apps 40 (no `*`), unidentified event 30 for another app | 40 | 70 | 70 | 70 | 70 Insights, 40 Home (both estimates) |

### Family calendar; single date is today unless stated

| Fixture | Home | Ring | Trend (today) | 7-day total | R1–R6 |
|---|---:|---:|---:|---:|---:|
| One device: `*` 55, apps 40 + 30 | 55 | 55 | 55 | 70 | **55** |
| Same device: apps 70, then `*` 15 | 15 | 15 | 15 | 70 | **15** |
| A apps 70 (no `*`), B `*` 15 | 15 | 15† | 15† | 70† | **85** (estimate) |
| A `*` 50 + app 50, B app 30 (no `*`) | 50 | 50 | 50 | 80 | **80** (estimate) |
| Both complete: A 50/50, B 30/30 | 80 | 80 | 80 | 80 | 80 |
| Concurrent: A and B each `*` 60 | 120 | 120 | 120 | 120 | 120 |
| Empty-ID `*` 15 + identified A apps 40 (no `*`) | 15† | 15† | 15† | 40† | **55** (decision 5, estimate, mixed identity) |
| Identified A `*` 15 + unidentified apps 40 (no `*`) | 15† | 15† | 15† | 40† | **15**, app list 40 |
| Any of the above on a past day | n/a | n/a | as in the legacy table | as in the legacy table | same as today |
| A `*` 50 (no app rows), unidentified event 30 for another app | 50 | 50 | 50 | 50 | 50, app list 30 |
| Control: A `*` 50 + app 50, unidentified event 30 for another app | 50 | 50 | 50 | 80 | **50**, app list 80 |
| Rollover 23:55–00:05, apps 4 + 6, `*` 10 (two past dates) | n/a | n/a | 5, 5 | 10† | 10 (5/5) |
| Rollover, apps 5 + 5, `*` 10 | n/a | n/a | 6, 5 | 11† | **10** (5/5) |
| Rollover, ten apps of 1 minute each, `*` 10 | n/a | n/a | 10, 5 | 15† | **10** (5/5) |
| Rollover, apps 5 + 5, no `*` | n/a | n/a | 6, 4 | 10 | 10 (6/4) (estimate) |

In both tables, **bold** marks an R1–R6 value that differs from at least one current surface.

The two mixed-identity rows are Neon's cases (#1927 7760632848), measured by Codex (7760677352). Today's
readers give the same values whichever bucket carries the identity. The chosen rule gives 55 and 15,
so which bucket is identified changes the day. That difference is a deliberate design choice under
decision 5, not an accident of the rule.

The unidentified-event rows are Neon's clarification (#1927 7764206485), measured by Codex with the
unchanged `screenTimeTodayFromDb` and `buildChildInsights` on `c449c603c9` (7764237617). Whether device
A also has an app row changes today's readers, so each table carries both variants, and the row with
A's app row is the control. Under R1–R6 the day stays 50 in all four, because A reported a total. The
unidentified event reaches only the app list. An unidentified app row alone carries no mixed-identity
marker. These numbers describe the readers for these fixtures and say nothing about how often such
data occurs.

### Regression case: a five-minute window across family midnight (#1926)

Kimi-Mac showed that Child Android produces this at its normal upload cadence when the device's time
zone differs from the family calendar (7760012254). The splitter dates a slice by the device's zone,
and no Android code reads the family zone, so the client cannot prevent it. Codex reproduced it
through the unmodified window validator, telemetry writer, series report and Insights reader at
`c449c603c9` with synthetic in-memory storage (7760086008). The family calendar is UTC, the child
date is 16 Dec, each window is accepted once with `totalMinutes` 2, and nothing else is uploaded
between the two reads. Pairs are 15 and 16 Dec in that order; every current value is measured (†).

| UTC window | App minutes | Stored `*` days | Insights total | Trend, read on 16 Dec | Trend, read on 17 Dec | R1–R6 (both reads) |
|---|---|---|---:|---|---|---|
| 23:57–00:02 | 1 + 1 | 1, 1 | 3† | 2, 1† | 2, 1† | **total 2, trend 1, 1** |
| 23:57–00:02 | 2 + 0 | 1, 1 | 2† | 1, 1† | 1, 1† | total 2, trend 1, 1 |
| 23:58–00:03 | 1 + 1 | 1, 1 | 3† | 1, 1† | 1, 2† | **total 2, trend 1, 1** |
| 00:00–00:05 | 1 + 1 | 0, 2 | 2† | 0, 2† | 0, 2† | total 2, trend 0, 2 |

Two symptoms show here. In the first row, both 1-minute apps go to the longer side of the 3:2 split,
so the 15 Dec app sum is 2 against a stored total of 1; no tie is involved. In the third row, the
split goes the other way, and the 16 Dec trend point moves from 1 to 2 only because that date is no
longer today (today reads the series, past days the maximum; Context item 2).

**Acceptance for these rows:** the Insights total is 2 on both reads, and the trend equals the stored
`*` days on both reads. The app breakdown is kept and checked separately as attributed time (R3).
Each row must be read on both dates, because a test that reads only on the child date passes the
third row. These rows establish API behaviour on synthetic inputs only, not how often this happens
on a handset, and they have no enforcement effect.

### Control: a split that rounds to zero (Codex, #1927 7762288405)

Codex ran the unmodified `validateUsageWindows`, split and allocation helpers, plus
`buildWindowDailyRows` extracted from main `c449c603c9`. The window was the same local 23:57–00:02
on 15–16 Dec, read in UTC and in Asia/Dubai, with one identified device and one app and matching
total and app minutes. The stored rows are measured. The last column applies R1 on paper to an added,
separate one-minute eligible event on 16 Dec for the same device and app.

| Window minutes | Stored `*` days | Stored app rows | With the separate 16 Dec event, under R1 |
|---|---|---|---|
| 1 | 15 Dec only: 1 | 15 Dec only: 1 | 1 + 1 = **2**; 16 Dec is an estimate (no `*` that day) |
| 2 | 1 and 1 | 1 and 1 | 1 + 1 = **2**; 16 Dec uses its stored `*` 1 and the event reconciles against it |

Without the event, the first row gives 1, the window's own total. The second row is the control
against counting the event twice. These rows do not show that a handset sent overlapping reports or
that a duplicate occurred. They pin the rule only: a rounded absence does not suppress genuine
fallback time, and a stored total still absorbs an event on its date. Existing assertions and
collection are unchanged.

### Existing assertions (K31's inventory, #1926 7759732509)

These stay valid under R1–R6, with no edits:
- `usage-model.test.ts:97–108` gives 55, 70 and 0. The rows there carry no `deviceId`, so they form one unidentified bucket (R1b).
- `usage-model.test.ts:110–126` gives the series 90, 0 and 60 over two devices.
- `usage-model.test.ts:484–530`.
- `usage-archive-tail-1842.test.ts`.
- `usage-telemetry-windows-1729.test.ts`.
- `insights-daily-extra-time-db.test.ts:55–143`.
- `insights-v2.test.ts:66–218`, which gives 145 with trend points 60 and 85.
- `insights-v2.test.ts:333–419`.

K31's one conflict, `insights-v2.test.ts:421–471`, was against the earlier text that lacked the event-only clause. R1b now keeps it at 70 (30, 40). No existing test pins the today and past-day divergence or the rollover rounding. Both need new rows, not edits to existing ones, including the four regression rows above.

## Decisions

Codex accepted these design choices for the design document only (#1927 7763782506 for 4 and 5,
7764024560 for 1, 2, 3, 6 and 7). They change no production code, enforcement or release. The ADR
stays proposed until independent review.

1. **Per device and date (R1).** Use the device's `*` total. Where it is absent, use that
   device's reconciled attributed time, as an estimate. This replaces the child-wide reading of
   ADR-0013 decision 3 and of `screenTimeTodayFromDb`. The existing unidentified-source rules (R1b)
   are kept.
2. **No maximum (R2, R3).** Sum the per-device contributions for each date, and sum the daily
   series for a window. The result is never raised to a larger app or event sum. A date keeps its
   value when it moves from today into history, unless its inputs change. This withdraws "A2" from
   the #1926 comparison: the rollover counterexample shows that any maximum over attributed time
   breaks conservation.
3. **A second identified device's events count (R1a, 40 → 70).** Its eligible event-only minutes
   count as an estimate. The same-device overlap control is kept. Before implementation, the
   unverified assumption that a retried event is stored once (Sources and identity) must be
   recorded as a precondition of that work.
4. **Markers (Markers on a day).** The API keeps estimate and mixed identity as separate markers,
   with per-surface derivation and inheritance by window total and average. The first Parent
   revision adds no separate visible label for either. It uses the general caveat specified in the
   proposed Parent designs, "Recorded time may be incomplete or change later." (#1058 brief,
   #1929). The English catalog at `c449c603c9` does not contain that line yet. Rendering and
   accessibility are implementation checks. A dedicated label, if ever wanted, goes to UI/UX and
   the language Bureaus.
5. **Mixed identity (R1b).** Sum the recorded totals and mark the date as mixed identity: 75 with
   an identified total, 55 with identified apps only (Home moves from 15 to 55). The
   unidentified-only fallback and the separate rule for unidentified app rows are unchanged. Parent
   never infers two distinct devices. No live count of stored rows is needed. The rationale is
   under Alternatives considered.
6. **Legacy UTC.** The same rule applies. For a device whose total (55) is smaller than its apps
   (70), Insights moves from 70 to 55, matching Home's fallback. The measured total 55 and the
   attributed 70 stay separately labelled figures.
7. **Home "time left" (R6).** The wording stays under #1929. This ADR settles no enforcement or
   time-left behaviour.

## Alternatives considered

- **Keep the child-wide `*` rule and fix only the Insights display (A2).** It hides the 70 → 15 drop
  in Insights, but it still undercounts B's total (70 instead of 85). It also breaks conservation at
  midnight (10 → 11–15). Rejected.
- **Per device, the larger of the total and the app sum** (K31's first trace). It breaks the
  device-time contract (55 becomes 70) and #1442's meaning of the limit. Withdrawn by K31
  (7759419617).
- **Deduplicate across devices by time interval.** `UsageTelemetryWindow` stores each accepted
  upload window's start and end (`schema.prisma:583–595`). Those times bound an upload, but they do
  not say when within it the screen was actually in use. Two overlapping windows from two devices
  therefore cannot tell concurrent use apart from use one after the other. Deduplication would need
  the active intervals themselves, which the server does not store. Out of scope: concurrent use
  stays device time, and Parent makes no over-limit claim (#1058).
- **Sum every source.** It double-counts telemetry and activity for the same minutes. Rejected.
- **Drop the unidentified total whenever an identified device has minutes for the date**
  (decision 5's alternative). It gives 20 and 40 where the chosen rule gives 75 and 55. Summing can
  double-count if the empty-ID rows are an older copy of the same device's minutes. Dropping can
  undercount a second device that never sent an ID. Rejected, for four reasons:
  - The stored rows cannot tell the two apart. Codex ran the calculation in
    `usageModel.ts:646–665` at `c449c603c9`: stored totals 25 (empty ID) and 30 (identified), with
    app rows 15 and 20, give 55 recorded and 35 attributed (#1927 7763356021). The same rows fit one
    device with overlapping records or two distinct devices.
  - Codex took an invented grid of all 3,600 whole-minute pairs from 1 to 60, comparing an
    unidentified total alone with the first arrival of an identified total. Dropping lowered the
    day in 1,770 cases, and summing in none. This describes the grid only, not how often families
    meet the case.
  - Dropping would also need a rule for the unidentified app rows, or the app list would exceed the
    day (Neon, #1927 7763297695).
  - On the reviewed writer paths, no writer produces an empty-ID total (K31, #1927 7763707746). So
    the choice matters only for legacy or unknown stored rows, and summing keeps today's totals
    there (75 stays 75).

## Consequences

- A day's number can go down after a late upload (R5). Parent copy must never present it as final
  or as a promise of time left, and a caveat must not imply that the number can only grow.
- The app list can add up to more or less than the day total. The #1058 brief has to label the two
  differently, and the total must not be called app time.
- Unidentified app minutes without a total stay conservative: they raise a day only when no device
  reported a total, so a second device whose events carry no ID can still be undercounted. An
  unidentified **total** does raise the day (R1b, decision 5), and can double-count if it is an
  older copy of an identified device's minutes.
- Home and Insights can still differ while the legacy cache path exists (R6).
- Implementation needs one shared per-device function, used by `aggregateUsageRows`,
  `screenTimeTodayFromDb` and the Insights reader. The readers need `deviceId` in their row
  selection. These are code changes only, with no new storage.
