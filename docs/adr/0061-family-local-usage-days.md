# ADR-0061 — Family-local calendar days for screen-time reports

- **Status:** accepted by the architecture lead, with rollout conditions
- **Date:** 2026-12-12
- **Related:** #1712, #1701, #1729, #1731, ADR-0013 and ADR-0020

## Context

The Parent Home card chooses the day's cap using the family clock and subtracts usage from a UTC-day total. Between local and UTC midnight, a family can see the new cap reduced by the previous day's activity. Screen time and Insights read the same UTC rollups. Android counts against local midnight. #1701 already uses `Family.timezone` for extra time.

## Decision

Use `Family.timezone` as the reporting calendar for a child's Home, Screen time and Insights views. The same date selects the day's limit, usage and acknowledged extra time. Compute dates from instants with the existing IANA timezone helpers. Store each date as a calendar label. A SQL `DATE` need not encode the UTC instant of local midnight.

Keep the existing `AppUsageDaily` UTC rollups as historical data. Add an independently keyed local-day rollup so the two calendar bases cannot share a row. Write new usage only to the applicable calendar: a dual write after local midnight could count new minutes in the previous UTC date as well as the current local date. Record the first date of local coverage and use the local rollup from that date, including when it is empty. Earlier date labels still use the UTC archive. A family already using local storage stays on that storage if it switches to UTC. An older API can still read UTC rows after a rollback, but its reports omit the minutes the new API wrote only to local storage. The local rows remain available when the new API returns.

Telemetry from existing clients gives a delta without a per-event breakdown. Assign those minutes to the family date at receipt. The first local day after deployment can be partial, and an upload spanning midnight can still carry minutes from before it. For persistent activity events, assign the day using each event timestamp and store its day together with the daily write in a single transaction. The old nightly job excludes those activity records from UTC reconciliation. A timezone change affects subsequent reports. Stored day labels stay fixed. The companion client work in #1731 includes an Android diagnostic for the effective limit, used minutes, bonus and day type.

## Families without a timezone

A family with `timezoneSource = default` uses the existing UTC usage rows. It can still see the old difference around device-local midnight until its zone is set. The login routes in `auth.ts` accept an IANA timezone and fill the family once. The Parent app change tracked in #1731 will read the native IANA zone from the owner's phone after signing in or restoring a session at app start, then submit it to the owner-only action in `family.ts`. That action cannot change a timezone already set by a device or explicitly chosen in Family settings. Older API or Parent builds can continue with the UTC fallback. The real PostgreSQL test `a default family stays on UTC until a parent signs in with a device timezone` covers the login fill and a subsequent login from another zone. The app-start fixture covers the authenticated setter, a retry and a request with a mismatched family ID. Before production enables the client hint, update the privacy notice and Play Data safety disclosure for the single IANA zone submitted per family. The hint contains an IANA zone identifier only.

## Phone and family date differences

Child currently resets its allowance at phone-local midnight. If the phone is in a different timezone from the family, the Parent report can still show the prior day's usage while Child shows a fresh allowance, or the reverse. An old telemetry upload can also arrive after the reporting day changes. #1729 tracks dated usage windows and splitting uploads across midnight. This cut keeps the family reporting policy and does not change the Child enforcement clock.

## Rollout

Apply migration `0065_family_local_usage_calendar` before starting the API version in this change. Stage it in its own cut after the #1701 staging API and matched Windows device row. The existing tester build hold is decided on #1701, independently of this rollout. Check the family clock and history through the staged API before promoting clients that depend on the date field.

## Reasoning and alternatives

A family calendar gives all parental surfaces, child allowances and extra-time reports one reporting date. Per-device timezones would let the day change when a child travels and give a family with two devices multiple definitions of today. Reinterpreting existing UTC aggregates as local dates would move activity between days without the original timestamps. Summing both bases would count the same minutes twice during the cutover. Separate storage has a bounded cost under the existing retention policy and lets the rollout preserve historical rows.

## Evidence required

- Real PostgreSQL rows cover a default UTC family and the UTC+3, UTC+4 and UTC+8 rollover fixtures. Verify that the same totals survive a Redis flush.
- Use the same cap, usage and bonus inputs on Child and Parent. Confirm Home, Screen time and Insights agree on the remaining time and the family date.
- Cover the day boundary across a daylight-saving change and legacy UTC history under retention, reports and erasure.
- Verify that a per-device telemetry retry or a partial rollout does not make one reported day count both calendar bases.
