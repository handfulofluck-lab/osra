# ADR-0075: Server-resolved usage days for the Today and Weekend cards

Status: proposed. This records the #1058 dashboard design for the Today and Weekend (rest-day) top-app cards,
drafted on #1058 in revisions 1 to 5 (Claude 7785929364, 7786181695, 7786405392, 7786828601, 7787189475) with
Codex's checks (7785243217, 7785770552, 7786068489, 7786307809, 7786719664, 7786792590, 7787077713, 7787320116, 7787780403),
K31's source audits (7785092601, 7785459457, 7785870862, 7786275827) and Neon's reviews (7785394696, 7785999820).
Design only: this ADR changes no production code, API, storage, threshold, assertion or enforcement. Line
references are to `0ea3ea2433`. Codex reserved the number (7786068489).

## Context

The #1058 dashboard ranks the apps a child used **today** and on the **most recent fully elapsed block of
non-school days** ("Weekend"). Parent cannot do this safely from today's API:

1. **No calendar basis on the wire.** `GET /v1/reports/usage` (`services/api/src/routes/reports.ts:97–115`)
   returns `{childId, days, totalMinutes, series, archiveOverlaps, archiveTail?}` with no calendar metadata.
   `/v1/family/me` strips `usageLocalStartDay` and `usageCutoverAt` (`services/api/src/routes/family.ts:154`).
   Parent cannot tell two same-timezone children with different start dates apart, nor an invalid stored zone
   that the server silently treats as UTC (`usageModel.ts:786`).
2. **A partial UTC day can exist with no archive object.** `usageArchiveTailDay(calendar)`
   (`services/api/src/lib/usageModel.ts:755–760`) is derived from the persisted calendar, not from rows. For a
   Dubai-midnight cutover on Mon 14 Dec it returns Sun 13 Dec even when Sunday has no rows, so `archiveTail` is
   null and `archiveOverlaps` empty (Codex 7785770552). When `includedInSeries` is true the partial tail is
   already inside `series` (`usageModel.ts:969–970, 989`).
3. **Missing days are zero-filled** (`usageModel.ts:972`) and no stored field says a device reported a day, so
   "missing" and "measured zero" cannot be told apart.
4. **Two minute sources.** The recorded total of a day follows ADR-0074 per device
   (`recordedUsageDayDetail`, `usageModel.ts:581–675`), while the Insights app list uses a child-wide per-(app,
   date) attribution (`services/api/src/lib/insightsV2.ts:489–502, 735–765`), kept deliberately by #1931
   (7767402276). Mixing them reverses rankings (Decision 4).
5. **Which days are "weekend".** With a family calendar, Insights uses the configured `schoolDays` (ISO, Mon = 1)
   or the default `[1..5]`; without one it uses UTC Saturday/Sunday (`insightsV2.ts:311–318, 771–772`). An
   explicitly empty saved list survives decoding (`apps/parent-app/lib/api/models.dart:642–654`) and is shown as
   Mon–Fri (`apps/parent-app/lib/features/dashboard/home_p07_screen.dart:163–168`).

## Decision

### 1. Server-resolved fields (option A)

`GET /v1/reports/usage` gains **additive, optional** fields under **new names**. Raw `usageLocalStartDay` /
`usageCutoverAt` stay internal. No device list or device identifiers are added.

**Existing fields are unchanged.** `totalMinutes`, `series[].minutes`, `series[].apps`, `archiveOverlaps` and
`archiveTail` keep today's values and meaning (`reports.ts:97–115`; `series[].apps` comes from
`aggregateRecordedRows`, `usageModel.ts:850–858, 1041–1042`, and Parent reads it in `UsageDay.fromJson`,
`apps/parent-app/lib/api/models.dart:2358–2361`). Insights and the existing Parent readers keep these semantics
(#1931, 7767402276). The card reads only the new fields below, so no existing reader sees a different number.

Per response:

| Field | Meaning |
|---|---|
| `calendar { mode: local \| legacy_utc, timeZone }` | `legacy_utc` when the child has no family calendar; `timeZone` is the **effective** zone, including the invalid-zone UTC fallback |
| `today` | the calendar date the server used (`usageDay(now, zone)`) |
| `pairedAppDetail: all \| some \| none \| no_devices \| unknown` | **current** pairing only (`pairedAt` set), per the capability map below; never says what was paired on past dates |
| `pairedAppDetailLimit: none \| ios \| other \| mixed \| unknown` | which platform families among current paired devices cannot report per-app time |

Per `series` day:

| Field | Meaning |
|---|---|
| `restDay` | the same membership test as `limitForIsoDay` (`insightsV2.ts:314, 316–317`) **without** its limit conditions: legacy → UTC Sat/Sun; calendar → not in `schoolDays` (absent or `[]` → `[1..5]`). Never derived from limit values |
| `basis: utc \| local \| local_and_utc` | from the source the server selected when the day has rows; for a zero-filled day from the query boundary (`!calendar \|\| d < localFrom` → `utc`, else `local`; `usageModel.ts:914–929, 964–971`). **Event-only basis (revision 4):** a contributing event takes its stored day's basis (`usageLocalDay` set → `local`, else `utc`); a day whose event and row bases differ is `local_and_utc`, and the mixed-basis rule (3.2) applies |
| `transition: none \| time_zone_change` | set for `usageArchiveTailDay(calendar)` **even with no rows**, and for overlap days |
| `recordedMinutes`, `estimate`, `mixedIdentity` | ADR-0074 via `recordedUsageDayDetail(rows, eligibleEvents)` |
| `attributedApps[]` | **new, optional**: the Insights child-wide attribution for that date (Decision 4). Distinct from the existing `apps`, which is unchanged. Omitted = not read (W12); present and `[]` = read, no attributed app |
| `observedAppDetail: attributed \| total_only \| none_observed` | from the reconciled day: any app above 0 / recorded above 0 with no app / neither |
| `reporting: unknown` | every day, until stored coverage exists (`complete \| partial` need a later ADR) |

**Platform capability map** (`services/api/src/routes/devices.ts:73` allows five values): `android` and
`windows` can report per-app time; `ios` (#1046), `macos` and `chromebook` cannot on `main`; any unrecognised
value makes `pairedAppDetail` `unknown`. Unsupported or unknown never implies full coverage.

**Event eligibility** for both `recordedMinutes` and `attributedApps[]` is exactly the Insights filter
(`insightsV2.ts:503–553`): `app_usage` only, `live` skipped, cutover-overlapping events skipped, family-calendar
events only on stored trend dates. It is extracted into one shared server function so the card and Insights
cannot diverge.

### 2. Which block the Weekend card shows

The client walks the server flags; it does no date arithmetic. The block is the **most recent fully elapsed
consecutive run of `restDay` days before the block that contains `today`**. Today being the last day of the
current block still leaves that block in progress. A dedicated Weekend request returns **14 labelled dates**,
which covers the furthest case (12 days back; Codex and Neon enumerated all 126 × 7 = 882 school-day patterns
and weekdays, 7785243217 / 7785394696). A user-selected range is never extended, and an older block is never
picked because it has more data. All seven school days means no block (the no-weekend state).

**Title rule** (Codex copy review, osra-security#183 7786720444; #1058 7786738888): "Weekend" when the block is
1–2 days and includes Friday, Saturday or Sunday; otherwise "Day off" (one day) or "Days off" (two or more).
Codex's enumeration of the 42 distinct 1–6-day blocks gives 7 / 4 / 31 (7786792590). The Screen Time limit label
(`stWeekend`) is unchanged. The date range sits on its own line under the title.

### 3. Card rules

1. **One basis across the whole block:** all `utc` → the range is labelled "(UTC)", even if the family now uses
   another zone; all `local` → no label, unless the effective `calendar.timeZone` is UTC (fallback).
2. **Mixed basis** (a mix of `utc`/`local`, any `local_and_utc`, or any `transition ≠ none`): show the transition
   note and **withhold the ranking**, even with no partial-day marker. The local row stays in `series`.
3. **Attributed apps** in a single-basis block → a **qualified** ranking ("Recorded apps" + "Based on time
   recorded so far"). `reporting` is `unknown`, so the list is never presented as a complete day, and the card
   never reconciles the attributed sum against the recorded total.
4. **`total_only`:** every block day → keep the recorded total and say the app details are unavailable, never
   "0 min" or "nothing recorded"; some days → heading "Partial list of apps" plus a line per `total_only` day.
5. **`none_observed` on every block day** (with reconciled inputs) → "Nothing recorded for this period yet."
6. **Capability notices:** `pairedAppDetailLimit == ios` → the existing `iphoneAppDetailsTitle`; `other` or
   `mixed` → the generic "Some of {child}'s devices don't share app details."; `unknown` (including a failed read)
   → **no notice**, and the qualified ranking stays. The full iPhone state (W11) appears only when
   `pairedAppDetail == none`, `pairedAppDetailLimit == ios` and the block has no attributed app. Historic rows are
   never attributed to an iPhone.
7. **Unavailable (W12)** is reserved for missing inputs the card needs: a new field omitted (older server or a
   failed server read; an omitted `attributedApps` is never treated as `[]`), the event read or rules read
   failed, or rules still loading. A present, empty `attributedApps` is a successful read and follows
   `observedAppDetail`. The card never falls back to the legacy `apps`; a rollups-only response is W12, never
   `none_observed`.
8. **Ties:** minutes, then display name, then package id (never shown), as `insightsV2.ts:762–765`.
9. **Today card:** ranked by `todayMinutes > 0`; all-zero → the existing `homeRecordedUnavailable`, never "0 min";
   capability and unavailable rules as above.

### 4. Ranking source

The card's app minutes for a block are, for each app, the sum over the block's dates of
`max(stored app minutes summed across devices, eligible event minutes summed across devices)` for that date:
the Insights per-(app, date) map before window aggregation, filtered to the block dates. The recorded total
stays per device (ADR-0074). Taking one maximum after summing the block, or per-device maxima before summing,
both change first place (Decision tests T34–T36). Any change of attribution policy belongs to a separate #1926
decision; #1931 is not reopened.

### 5. Copy (English source, draft; translations by the Bureaus)

The body is independent of the heading, so every body works under Weekend, Day off and Days off.

| State | Body |
|---|---|
| Mixed basis with records (W8) | "Some time was recorded in UTC and some in the family's time zone, so we can't rank apps for this period." |
| Transition flag, no records | "This period crosses a change in how days are counted, so we can't rank apps for it." |
| Unavailable (W12) | "App details are unavailable right now." |
| `total_only`, every day | "{duration} recorded. App details are unavailable for this period." |
| Some days `total_only` | heading "Partial list of apps" + "App details are unavailable for {day} ({duration} recorded)." |
| `none_observed` | "Nothing recorded for this period yet." |
| Generic capability limit | "Some of {child}'s devices don't share app details." |
| iPhone limit | existing `iphoneAppDetailsTitle` |

French drafts: Neon 7786888623 / 7787228627. Arabic: the Arabic Bureau.

## Status of earlier #1058 rules

| Earlier rule | Status |
|---|---|
| Legacy families use UTC Sat/Sun like the Insights trend (7785158843 addition 1) | kept (Decision 1 `restDay`, 3.1 "(UTC)") |
| "Most recent completed weekend inside the requested range" (7785158843 addition 2) | superseded by Decision 2 (dedicated 14-date request; never extend a selected range) |
| Keep the title "Weekend" for every block (7785436457 point 2) | superseded by the title rule (Decision 2) |
| "(UTC)" only when the effective zone is UTC (revision 1, test 16) | superseded by basis-driven labelling (3.1) |
| `appDetail` over contributing devices (revision 1) | superseded by `pairedAppDetail` / `pairedAppDetailLimit` / `observedAppDetail` (revisions 2–3) |
| `observedAppDetail` from stored rows only (revision 2) | superseded: computed from the reconciled day (revision 4) |
| "Same attributed apps" as per-device detail (revision 4) | superseded: Insights child-wide attribution (Decision 4) |
| W13 "missing vs zero shows as W12" and any case treating unknown capability as unavailable | superseded: unknown capability or reporting keeps the qualified ranking; W12 only for missing inputs (3.6, 3.7) |
| W8 "Before time zone update" chip and "your time zone" | superseded by the neutral, family-zone copy (Decision 5) |
| The card's per-day map named `apps[]` (revisions 2–5) | superseded: the new map is `attributedApps[]`; the existing `series[].apps` stays as shipped (Decision 1, T37) |

## Verification plan (tests for the implementation)

Server, against the real `buildUsageSeriesReport`, `usageArchiveTailDay`, `recordedUsageDayDetail` and the
shared Insights eligibility and attribution functions:

- **T1–T2:** `calendar` for legacy (`legacy_utc`/UTC), a valid zone, and an invalid stored zone (effective UTC);
  `today` equals `usageDay(now, zone)`.
- **T3 `restDay`:** Mon–Fri; Sun–Thu; Mon, Tue, Thu, Fri; Mon only; all seven; absent; explicit `[]` (display
  Mon–Fri, saved `[]` untouched); legacy UTC Sat/Sun whatever `schoolDays` says; weekend limit equal to the
  school-day limit (membership never from limits).
- **T4 `transition`** (Dubai-midnight cutover Mon 14 Dec): Sat A 50, no Sunday rows → Sun 13 flagged with null
  `archiveTail`; zero-only Sunday row → flagged; Sunday B 5 → flagged, `includedInSeries` true, total 55; a
  UTC-midnight boundary → nothing flagged; an overlap day → flagged.
- **T5 `basis`:** local only, UTC only, both (`local_and_utc`); zero-filled day before `localFrom` → `utc`, on or
  after → `local`.
- **T6–T7:** `estimate` / `mixedIdentity` match `recordedUsageDayDetail`; `reporting` is `unknown` on every day.
- **T8 capability:** Android-only `all`/`none`-limit; Android + iPhone `some`/`ios`; iPhone-only `none`/`ios`;
  no devices `no_devices`; Android + macOS `some`/`other`; iPhone + macOS `none`/`mixed`; unrecognised platform
  `unknown`.
- **T9:** no `usageLocalStartDay`, `usageCutoverAt` or cutover instant in the response.
- **T29–T33 reconciled inputs** (Codex 7786719664; rollups → reconciled, recorded / attributed): no rollup +
  18-min event 0/0 → 18/18 (T29); total 40 + same-device event 18 → 40/18; total 40 + app row 18 + same-app event 25 →
  40/25 (app 25, never 43; T31); total 40 on A + app row 18 on B → 58/18; iPhone-only today with historic Android rows
  → qualified ranking, no iPhone attribution, W11 suppressed. Eligibility subcases: a `live` event, a
  cutover-overlapping event and a calendar-family event on a non-trend date never make a day `attributed`.
- **T34–T35 split device** (Codex 7787077713, one date, no totals): A rows Video 40, Music 55 + A event Video 30
  → recorded 95, ranking **1. Music 55**, 2. Video 40; the same event on B → recorded 125, ranking still
  **1. Music 55**, 2. Video 40.
- **T36 multi-day** (Codex 7787320116): Video Sat rows 20 + 20 / event 10, Sun row 10 / event 30 → Video
  40 + 30 = **70**, first, ahead of Music 55; an unrelated Monday app at 150 stays outside the block; equal
  minutes sort by display name, then package id. Each of T29–T36 also equals the Insights list for the same dates.
- **T37 compatibility** (Codex 7787780403), against the real `buildUsageSeriesReport` + `aggregateRecordedRows`:
  T29 keeps legacy `minutes` 0 and `apps` `[]` while the new fields carry `recordedMinutes` 18 and
  `attributedApps` Video 18; T31 keeps legacy `minutes` 40 and `apps` Video 18 while the new fields carry
  `recordedMinutes` 40 and `attributedApps` Video 25. `totalMinutes`, `archiveOverlaps` and `archiveTail` equal
  the values at `0ea3ea2433` in both cases, and `UsageDay.fromJson` decodes the same legacy values.

Client (unit tests and the card's frame test):

- **T10:** the block walk for the W1–W5 dates (#1058 7785436457), with the in-progress block excluded.
- **T11:** no-weekend; schoolDays absent and explicit `[]`; W12 for absent fields, failed reads and loading;
  `attributedApps` omitted → W12, while `attributedApps: []` with `observedAppDetail` `total_only` or
  `none_observed` → that state, never W12; the legacy `apps` is never used as a fallback.
- **T12:** the ranking is withheld whenever any block day has a mixed basis or `transition ≠ none`.
- **T13:** W10 / W11 / generic notice / no notice are driven only by `pairedAppDetail`, `pairedAppDetailLimit`
  and `observedAppDetail`; unknown never reads as iPhone-only, complete or unavailable.
- **T14–T16:** ties; Today all-zero; "(UTC)" for a fully pre-cutover weekend under Asia/Dubai, mixed basis
  withheld (Sat UTC + Sun local after a UTC-midnight boundary, same Sat 50 / Sun 12 rows), and a local block
  unlabelled.
- **T17 frames:** EN and AR at 390, and at 320 with text really at 200 % for the starred states (W1, W4, W5,
  W8, W10, W12), including the stacked app/minutes row and the date range on its own line; AR ranges isolated
  and Latin app names `firstStrongIsolate`.
- **T20–T28** (revision 3): unpaired since; no paired devices; unknown vs none observed; `total_only` all days
  and some days; Android + macOS generic notice; Android + iPhone iPhone note; unrecognised platform; older
  server; iPhone + macOS with no rows → generic state, not W11.

Static design references (not rendered evidence): osra-security `claude/review-frames-1058`,
`review-frames/1058-adr0075-mockups/` (rev 3 `55941ba640`; Codex review 7786297006, 7786720444).

## Alternatives considered

- **B. Expose raw `localStartDay` / `cutoverAt` / zone and reconstruct on the client.** Rejected: it duplicates
  `familyUsageCalendar` (DST, invalid zone, persisted cutover) in Dart, drifts from Insights, couples two
  responses, and sends internal migration state to every client.
- **C. The server returns the block itself.** Deferred: it removes the client walk but adds a second copy of
  the rule. Revisit only if the walk shows bugs.
- **Per-device app ranking** (`recordedUsageDayDetail` app maps). Rejected for this card: it disagrees with the
  Insights list (T35); a policy change belongs to #1926.
- **Rollups-only flags.** Rejected: a stored-row flag can say "nothing recorded" while Insights shows 18 min
  for the same date (T29).

## Consequences

- One endpoint gains additive fields under new names; existing fields and their values are unchanged (T37), old
  clients ignore the new ones, and a new client with an old server shows W12.
- The Insights eligibility and attribution code must move into shared functions before the card uses them.
- `reporting` stays `unknown`; completeness and the measured-zero distinction need stored coverage metadata and
  a later ADR. `UsageTelemetryWindow` receipts are positive evidence only. By default they expire after 90 days
  (max(`RETENTION_DAYS`, 30), `RETENTION_DAYS` default 90; `usageModel.ts:47–50, 1196–1197`), while rollups keep
  365 by default (`ROLLUP_RETENTION_DAYS`, `usageModel.ts:80–83`). Both are configurable.
- The card can show a ranking whose attributed sum is below the recorded total; the qualifier says so.
- Custom rest blocks get new titles ("Day off", "Days off") that need translation in all seven languages.
