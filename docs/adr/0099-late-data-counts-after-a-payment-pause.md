# ADR-0099 — What a phone collected before it heard of a payment pause still counts

- **Status:** proposed. The server part is built with this record. The phone's part is a separate step.
- **Date:** 2026-12-26
- **Deciders:** Karim (maintainer) on the rule; Ahmed on the seven days and on what the number stands for; Claude (lead)
  on the form.
- **Related:** #2024 (the pause), #1900 (seven days), ADR-0068 (activity), ADR-0008 (consent).

## Context

Protection can pause after a failed payment (#2024). During a pause the server answers uploads with success and drops
them, so a phone does not send them again. A phone that was offline when the pause began has not heard of it. It goes on
protecting the child, and it still holds what it collected before. When it is back online, all of that would be lost,
although the parent had protection for it or nobody had told the phone to stop.

Karim's rule of 26 December 2026: the server takes later what an offline phone collected before it heard of the pause,
and never after a final end of protection.

## Decision

1. **The phone names a number, nobody compares clocks.** The rules already carry `service` and `serviceVersion`, which
   goes up with every pause and every return. An upload carries, in the header `X-OSRA-Service-Version`, the **highest
   `serviceVersion` the phone had heard with `running` when it collected the data**. It is not what the phone knows when it
   sends. Otherwise the result would depend on whether the rules or the upload go first.
2. **What the server does while the family is paused.** A number lower than its own: the upload is taken like on any other
   day. No header, not a plain number, the same number or a higher one: it is dropped as before. While the family is not
   paused the header is not looked at.
3. **Seven days** from the start of the pause that runs now, by the server's clock. After that nothing more is taken from
   a phone that says it has not heard. The phone keeps nothing longer than that.
4. **The end stays the end.** Pairing and consent are checked first on every one of these routes. After a withdrawal, an
   ended permission or a new pairing nothing is taken, whatever the header says.
5. **One request, one answer.** The pause is read once per request, so a part is taken or dropped as a whole. A phone sends
   data with different numbers in separate requests.
6. **Every answer during a pause says so**, taken or dropped, with `X-OSRA-Service: paused` and `X-OSRA-Service-Version`.
   The phone stops collecting then. What it collected before still goes out.
7. **Late alerts are shown like any other**, also those about the protection itself, which a pause otherwise holds back.
   They never change the line "Protection is paused" in the Parent app.
8. **SOS, ringing and removal with the parent PIN** never look at the header or the pause.

It covers messages and the lines around them, searches, videos, places, activity, app lists, usage, visited sites and
alerts from the device.

## Alternatives considered

- **The time on the data.** A wrong date on the phone would decide.
- **A mark on the server that the phone was told.** An answer that gets lost on the way would lose the data.
- **What the phone heard last when it sends.** A phone that asks for the rules first would lose what waits on it.
- **Take everything during a pause.** Apps that do not know the pause would go on collecting without an end.

## Consequences

- An app that never admits to having heard gets at most seven more days per pause.
- A `running` answer that arrives late, during a pause, switches a phone on until its next answer. What it collects then
  is taken as well, within the same seven days. The two cases can't be told apart.
- Taken data is checked and can raise alerts while the family does not pay. The number of days limits that cost.
- **A restored database can hold older numbers** than the phones have heard. Good data would then look like a number the
  server never gave. After a restore, and before the server answers, the numbers of all families must be raised.
- Until the phone sends the header, nothing changes.
- **No family build sends the header before an alert shows when the message was written** (#2349, #2350). Otherwise a late
  alert looks as if protection were running.

## Evidence

`services/api/test/paused-devices-db.test.ts` runs the real routes on PostgreSQL.
