# ADR-0074: Recorded usage across devices for Parent reporting

Status: proposed. This records the reporting rule drafted on #1926 (Claude 7759504173). It folds in
Codex's clarifications (7759358820, 7759541306) and K31's traces (7759168423, 7759419617). Codex
approved documenting the design only: this ADR changes no production code, storage, thresholds,
existing assertions or enforcement. Line references are to `c449c603c9`.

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
   `max(sum of days, merged app sum)` (:746).
3. **Rounding at midnight inflates the maxima.** A window that crosses midnight is split by rounding
   the total once and each app separately (`usageModel.ts:388–403`). A complete 10-minute window
   23:55–00:05 with two 5-minute apps stores `*` 5/5 and apps 6/4, and the Insights maxima then
   show 11. Codex checked all 42 partitions of ten minutes in that split: they show between 10 and
   15 (7759358820).
4. **Event-only days must survive.** A day with no rollup row but a raw event has to keep its
   minutes. `services/api/test/insights-v2.test.ts:421–471` pins this: 40 today plus a 30-minute
   event yesterday gives 70, with trend points 30 and 40.
5. **`ActivityEvent.deviceId` is nullable** (`schema.prisma:544`), and rollup rows built from such
   events can carry no device. An unidentified source must not become a second device.

The Parent Insights brief (#1058, rules 1–2) already avoids remaining-time and over-limit claims
while coverage and reconciliation are unknown. This ADR defines the number those rules display.

## Decision

### Sources and identity

- Each stored row and each event is attributed to the device that sent it, when the device is
  known. Rows and events with no device form **one unidentified group per child and date**. That
  group is never split, and it is never counted as a second device.
- Within one device, or within the unidentified group, each `(app, date)` takes the largest of its
  sources: `max(telemetryMinutes, activityMinutes)` per row (`usageModel.ts:642`), then the max of
  that and the raw events for the same app and date. This keeps the same-device overlap control:
  rollup 40 and event 30 for one app on one device and date give **40**.

### R1: one device's day

`V(d, D)` is device *d*'s `*` total for date *D* when it reported one. Otherwise it is the sum of
that device's attributed app minutes for *D*, and the day is marked as an **estimate**. The choice is
made per device, never for the whole child.

### R1a: a different identified device

An event from device B for an app and date is reconciled only against device B's own sources. If B
has no `*` for that date, the event counts towards B's fallback, as an estimate. So rollup 40 on
device A plus an event of 30 for the same app from device B give **70**. Today's readers show 40,
which makes this a departure (listed below).

### R1b: the unidentified group

For each app and date, the unidentified group adds only its excess over the identified devices'
attributed minutes for that app: `max(0, unidentified − identified)`. That excess is added to the
day, as an estimate, **only when no device of the child reported a `*` total for that date**.
Otherwise it appears in the app list but does not raise the day. The event-only fallback falls out of
this rule: a date with no rows and an unidentified 30-minute event gives 30, so
`insights-v2.test.ts:421–471` stays at 70, with trend points 30 and 40.

### R2: the child's day

`C(D)` is the sum of `V(d, D)` over identified devices, plus the R1b excess where it applies. It is
called **recorded usage across devices**. It is device time where devices reported a total, and
attributed time elsewhere. It is not elapsed time: two devices used in the same hour both count,
and no deduplication across devices is attempted. Insights reads this one value for every date
(the trend point, the window total and today's ring), and today gets no special case. No maximum
over attributed app sums or event sums can raise it.

### R3: the window

The window total is the sum of `C(D)`. The average divides by calendar days (ADR-0061). The app list
and category shares are attributed app time. They may add up to more or less than the total, and
that is not an error. Insights labels the total and the app breakdown differently (#1058).

### R4: conservation across dates

When a window crosses midnight, the per-date `*` values add up to the window's `totalMinutes`. That
already holds, because the total is rounded once (`usageModel.ts:388–393`). Because R1 uses the
device total whenever one exists, rounding the apps separately (:395–403) can no longer move the day
total. For a device with no `*`, the per-date fallback still conserves, because each app's split adds
up to that app.

A separate change is recommended but not required by this ADR: apportion each window's apps across
dates jointly, by largest remainder against that date's total, so the app list stops showing 6/4
for a 5/5 split.

### R5: corrections

A late upload can change `C(D)` in either direction. For example, a `*` total arriving after a
device's app rows moves the day from 70 to 15. The correction is applied without a warning. Parent
surfaces make no "time left" or "over by" claim that such a correction could contradict (#1058,
rules 1–2).

### R6: Home

`screenTimeTodayFromDb` should use the same per-device function as R1 and R2. Home still has a
separate legacy cache path that takes the larger of the Redis counter and the durable total
(`routes/family.ts:124–143`, #66). This ADR therefore does **not** promise that Home always matches
Insights.

### Not changed

Child enforcement and its clock (#1442, ADR-0061); ingestion and storage; thresholds; the nightly
rollup; existing test assertions.

## Planned verification rows (synthetic data, no implementation in this ADR)

| Fixture (one date unless stated) | Current Insights | R1–R6 | Matches current? |
|---|---:|---:|---|
| One device: `*` 55, apps 40 + 30 | 55 today / 70 past day | **55** | today yes (`usage-model.test.ts:97–107`); past days no (R2) |
| Same device: apps 70, then `*` 15 | 15 today / 70 past day | **15** | today yes (device time wins; R5); past days no (R2) |
| …then that device's `*` becomes 85 | 85 | 85 | yes |
| A apps 70 (no `*`), B `*` 15 | 15 | **85** | no: R1 |
| A `*` 50 + app 50, B app 30 (no `*`) | 50 | **80** | no: R1 |
| A `*` 50/app 50, B `*` 30/app 30 | 80 | 80 | yes |
| Concurrent: A and B each `*` 60 in the same hour | 120 | 120 | yes (device time) |
| Rollover 23:55–00:05, apps 4 + 6, `*` 10 | 10 | **10** (5/5) | yes |
| Rollover, apps 5 + 5, `*` 10 | 11 | **10** (5/5) | no: R2/R4 |
| Rollover, ten apps of 1 minute each, `*` 10 | 15 | **10** (5/5) | no: R2/R4 |
| Rollover, apps 5 + 5, no `*` | 10 | **10** (6/4) | yes |
| Event-only day: rollup 40 today, unidentified event 30 yesterday | 70 (30, 40) | **70** (30, 40) | yes (`insights-v2.test.ts:421–471`) |
| Same device: rollup 40 + event 30, same app and date | 40 | **40** | yes |
| Rollup 40 on A, event 30 from identified device B with no `*`, same app | 40 | **70** | no: R1a |
| A `*` 50, unidentified event 30 for an app A did not attribute | 50 | **50** | yes (R1b: app list only) |
| A apps 40 (no `*`), unidentified event 30 for another app | 40 today / 70 past day | **70** (estimate) | past days only |
| Legacy rows with no `deviceId`: `*` 55, apps 40 + 30 | 55 | **55** | yes (one unidentified group) |

In the "Current Insights" column, single-date rows are today with a family calendar, read from the ring and series (insightsV2.ts:737, :776). Past days currently take the maxima at :732–733 instead. The rollover and event rows are window totals, as Codex and the tests measured them.

Existing assertions I've read that stay valid: `usage-model.test.ts:97–107` (55, 70, 0), :109–125
(the series 90, 0 and 60, with two devices) and `insights-v2.test.ts:66–218` (window 145, trend
points 85 and 60, today's ring). The same goes for :421–471 (70; 30 and 40). K31 is preparing the
full inventory of API assertions on #1926. Any conflict it finds is listed here before an
implementation is proposed.

## Departures needing a decision

1. The per-device reading of ADR-0013 decision 3, and of `screenTimeTodayFromDb`, replaces the
   child-wide reading (R1).
2. Insights stops taking the maximum with app and event sums, for past days, the window total and
   today (R2, R3). This withdraws "A2" from the #1926 comparison: the rollover counterexample shows
   that any maximum over attributed time breaks conservation.
3. An identified second device's event-only minutes count (R1a: 40 → 70).
4. Whether Parent marks estimate days. This ADR only records them as estimates.

## Alternatives considered

- **Keep the child-wide `*` rule and fix only the Insights display (A2).** It hides the 70 → 15 drop
  in Insights, but it still undercounts B's total (70 instead of 85). It also breaks conservation at
  midnight (10 → 11–15). Rejected.
- **Per device, the larger of the total and the app sum** (K31's first trace). It breaks the
  device-time contract (55 becomes 70) and #1442's meaning of the limit. Withdrawn by K31
  (7759419617).
- **Deduplicate across devices by time interval.** That needs per-device intervals the server does
  not store today. Out of scope. Concurrent use stays device time, and Parent makes no over-limit
  claim (#1058).
- **Sum every source.** It double-counts telemetry and activity for the same minutes. Rejected.

## Consequences

- A day's number can go down after a late upload (R5). Parent copy must never present it as final
  or as a promise of time left.
- The app list can add up to more than the day total. The #1058 brief has to label the two
  differently.
- Unidentified sources stay conservative. They can raise a day only when no device reported a total,
  so a missing second device whose events carry no ID can still be undercounted.
- Home and Insights can still differ while the legacy cache path exists (R6).
- Implementation needs one shared per-device function, used by `aggregateUsageRows`,
  `screenTimeTodayFromDb` and the Insights reader. The readers need `deviceId` in their row
  selection. These are code changes only, with no new storage.
