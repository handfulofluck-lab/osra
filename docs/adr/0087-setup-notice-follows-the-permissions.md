# ADR-0087 — After setup, the permission notice follows the permissions

- **Status:** accepted
- **Date:** 2026-12-25
- **Deciders:** Claude (lead) proposed the rule; Ahmed (security) agreed on 25 Dec 2026.
- **Related:** ADR-0047 (the server owns the setup window, unchanged), #1208 (one row for each pairing), #2167.

## Context

ADR-0047 decides when the first setup of a phone is complete and what is sent in the first 30 minutes. This record is
about the time after that. A required permission can go missing then, for example when an app update needs a new one or
when it is switched off in the settings. The notice about it lives in one row for each pairing. The server learns the
state from the phone's reports, about every 15 minutes.

## Decision

1. The row keeps the permissions the parent was told about and that were not given back since (`openMissing` in its
   metadata). It is read and written under the device lock.
2. A missing permission that is not on this list raises the row again: unread, with the current time, one push, and the
   names of everything that is missing now.
3. A permission the phone reports as `granted` leaves the list silently. If it goes missing later, that is a new notice.
4. Any other state (`confirmed_unverified`, `not_applicable`, not reported) is unknown. It can't clear a permission from
   the list.
5. Nothing repeats while the same permissions stay missing. There is no cap on the number of notices.
6. The first 30 minutes stay as ADR-0047 has them. After a removal with the parent PIN, a missing device admin still
   gives no notice (#1419).

## Reasoning

A parent needs to hear about each new gap once. The list says what "new" means without comparing texts or times. The
device lock already orders the setup decisions, so the list needs no lock of its own. The server reads the row on every
report that has nothing missing, so a write that failed is made up by the next report.

## Alternatives considered

- **Compare with the phone's previous report.** No extra read, but a lost write or a repeated report changes the answer.
- **One row for each permission.** The parent would get several notices for one setup problem, which #1208 ended.
- **A time limit between two notices.** It would hide a real gap, and a limit needs its own decision.

## Consequences

- One more indexed read for each report of a phone with completed setup and nothing missing.
- Someone who switches a permission off and on many times causes as many notices as there are reports that show it.
- A report carries no time of its own. When two arrive at the same moment, the one stored last counts. A late `granted`
  between two `missing` reports leads to a second notice.
- A change that is undone between two reports is not seen.
- A row from an older version counts with the list it was sent with, so the update itself sends nothing.

## Evidence

`services/api/test/device-setup-one-notice-1208.test.ts` ("the notice follows the permissions") and
`services/api/test/device-setup-order-db.test.ts` (order of reports, on a real PostgreSQL). Not yet checked on a phone.
