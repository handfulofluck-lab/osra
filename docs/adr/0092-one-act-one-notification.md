# ADR-0092 — A permission turned off on the phone gives one notification

- **Status:** proposed
- **Date:** 2026-12-26
- **Deciders:** Claude (lead) set the rules in #2299. Ahmed (security) reads them before the merge, and Karim is asked.
- **Related:** ADR-0087 (stays as it is; this record adds the alert about the act), #1419, #2299.

## Context

When a child turns off a permission after the setup, the phone sends an alert about the act at once, for example
"Accessibility is off". Its next report, at most about 15 minutes later, shows the permission as missing, and the server
sends "A permission is missing". The parent gets two notifications for one act.

## Decision

1. **The act first:** it rings. The notice about missing permissions counts this permission as told until the phone
   reports it as `granted` or as back on.
2. **The notice first:** the act is stored and appears in the list, unread, without a notification. A notice covers one
   act for each permission it rang for, and only if the act comes within 30 minutes. Any other act rings.
3. A notice that rings for another permission still names everything that is missing.
4. An act counts only if it is stored, visible, of the same phone and pairing, and from after the setup.
5. An act and a permission belong together only if they mean the same thing. The phone's Location switch
   (`location_disabled`) is not the location permission: both ring.
6. An alert that rings for families with notifications off (`enabled_but_not_bound`) always rings, because the notice did
   not reach them.
7. The act is stored under the device lock that orders the notice. If the lock can't be had, the act goes out as before.

## Reasoning

In every silent case the parent has already been told that this permission is off, and it still is. Each doubt ends in a
second notification. The act carries its own mark (`openGrant` in the alert's metadata), so no migration is needed, and
an act that was not stored can't silence anything. The server writes both marks; a phone that sends them is ignored.

The 30 minutes are the time in which the phone repeats a failed upload seven times. The phone's own time of the act is
not used, because a child can change the clock.

## Alternatives considered

- **Hold the notice back for some minutes.** The parent would hear later about a permission whose act never arrives.
- **Never send the notice for permissions that have an act.** The phone may be stopped before it can send the act.
- **Merge both alerts into one row.** The two say different things, and the act is what the parent reviews.

## Consequences

- One more indexed read for each report of a phone with completed setup.
- A report from just before the act that arrives after it says `granted` and closes the act. The next report then rings.
- An act that was sent late, when the permission is already back, counts until the next report. If the permission goes off
  again before that and the phone sends no act for it, the parent has only the late act.
- Acts from before the update carry no mark. A permission that is missing during the update can ring once more.

## Evidence

`services/api/test/one-act-one-notice-2299-db.test.ts` (both orders and the same moment, on a real PostgreSQL) and
`services/api/test/device-setup-one-notice-1208.test.ts` (through the route). Not yet checked on a phone.
