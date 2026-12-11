# ADR-0060 — Family-local calendar days for screen-time reports

- **Status:** proposed for architecture review
- **Date:** 2026-12-12
- **Related:** #1712, ADR-0013, ADR-0020 and #1701

## Context

The Parent Home card chooses the day's cap using the family clock and subtracts usage from a UTC-day total. Between local and UTC midnight, a family can see the new cap reduced by the previous day's activity. Screen time and Insights read the same UTC rollups. Android counts against local midnight. #1701 already uses `Family.timezone` for extra time.

## Proposed decision

Use `Family.timezone` as the reporting calendar for a child's Home, Screen time and Insights views. The same date selects the day's limit, usage and acknowledged extra time. Compute dates from instants with the existing IANA timezone helpers. Store each date as a calendar label. A SQL `DATE` need not encode the UTC instant of local midnight.

Keep the existing `AppUsageDaily` UTC rollups as historical data. Add an independently keyed local-day rollup so the two calendar bases cannot share a row. Write new usage only to the applicable calendar: a dual write after local midnight could count new minutes in the previous UTC date as well as the current local date. Record the first date of local coverage and use the local rollup from that date, including when it is empty. Earlier date labels still use the UTC archive. A family already using local storage stays on that storage if it switches to UTC. An older API can still read UTC rows after a rollback, but its reports omit the minutes the new API wrote only to local storage. The local rows remain available when the new API returns.

Telemetry from existing clients gives a delta without a per-event breakdown. Assign those minutes to the family date at receipt. The first local day after deployment can be partial, and an upload spanning midnight can still carry minutes from before it. For persistent activity events, assign the day using each event timestamp and store its day together with the daily write in a single transaction. The old nightly job excludes those activity records from UTC reconciliation. A timezone change affects subsequent reports. Stored day labels stay fixed. The Android diagnostic records the effective limit, used minutes, bonus and day type, with no application names or identifiers. Reporting upload intervals split at midnight requires a separate wire change.

## Reasoning and alternatives

A family calendar gives all parental surfaces, child allowances and extra-time reports one reporting date. Per-device timezones would let the day change when a child travels and give a family with two devices multiple definitions of today. Reinterpreting existing UTC aggregates as local dates would move activity between days without the original timestamps. Summing both bases would count the same minutes twice during the cutover. Separate storage has a bounded cost under the existing retention policy and lets the rollout preserve historical rows.

## Evidence required

- Real PostgreSQL rows for UTC+3 and UTC+8 families prove that pre-midnight usage does not reduce the next day's allowance. Verify the same reading after a Redis flush.
- Use the same cap, usage and bonus inputs on Child and Parent. Confirm Home, Screen time and Insights agree on the remaining time and the family date.
- Cover the day boundary across a daylight-saving change and legacy UTC history under retention, reports and erasure.
- Verify that a per-device telemetry retry or a partial rollout does not make one reported day count both calendar bases.
