# ADR-0089 — A message or search sent again after a lost reply counts once

- **Status:** proposed. The server part is built with this record. The phone's half and every limit on the phone are
  separate steps.
- **Date:** 2026-12-25
- **Deciders:** Claude (lead) on the plan and its five points; Ahmed on the receipt's content and lifetime; Codex on the
  states. Limits on the phone are Karim's.
- **Related:** #1603, #1599 (retries move between two hosts), ADR-0068 (the same idea for site visits and lock periods),
  ADR-0073 and #1981 (one message seen twice by the phone, which is a different question).

## Context

A phone sends a message or a search again when no reply came. The reply can be lost after the server has stored the
event. Before this record the server then checked the item again, stored a second event and counted it twice in the
alert.

Two things make this harder than ADR-0068:

- The check asks an AI service and takes seconds. It can't sit inside one database transaction.
- The event and its alert are written one after the other, and the alert is grouped with others. The server can stop
  between the two.

## Decision

### 1. The phone's ID

`eventId`, a UUID the phone makes once per captured item and keeps over all attempts and hosts. It is optional on each
item of `POST /v1/social/scan` and on `POST /v1/content/search-event`. Without it, or with an unusable one, everything
stays as before. It counts per phone and route, and only for a request signed by that phone.

Two captures have two IDs, also with the same words. The ID never joins a notification with its screen copy.

### 2. The receipt

`UploadReceipt`, key `(deviceId, route, eventId)`. It holds a keyed digest of the content, the token and time of the
claim, `flagged` and the ID of the stored event. No words, sender or app. Severity and concern types stay in the event
only and are read there for a repeat, so there is no second table that ties a concern to a child's phone.

| State | How it is told | A repeat gets |
|---|---|---|
| claimed | `flagged` is null | 503 while the claim is younger than 60 seconds, then it takes over |
| stored | `flagged` is true and the event's `alertSettledAt` is null | 503 in the same way, then it finishes the alert only |
| done | nothing was flagged, `alertSettledAt` is set, or the event was deleted since | the first answer; if the event was deleted: `flagged` with severity `info` and no concern types, and nothing is stored again |

- **There is one marker for "this alert is dealt with"**, `SocialEvent.alertSettledAt` from #1981.
- **A claim has a token.** The transaction that stores the event also writes the answer, and only where the token is
  still its own. A first request that finishes after a takeover is rolled back and stores nothing.
- **Storing starts the 60 seconds again**, so a slow check doesn't shorten the time for the alert.
- **A failure or a refusal gives the claim back**, so the next attempt needn't wait.

### 3. An alert counts an event once

If the server stopped between the alert and its marker, the repeat first looks for an alert that counts this event
already: `primarySocialEventId` for the event that opened the alert, `appliedDeferredIds` for the others. The displayed
list `sourceEventIds` isn't used, because it keeps 25 only. If there is one, the event isn't counted again. The push may
be what was missing. So the alert notes in `eventNotices` which event was announced and with which delivery (IDs only,
the last 20). The repeat sends exactly that delivery once more, also when newer messages were announced in between. An
event without a note gets no push: it waits for the summary, or its words were told already (ADR-0091), or it is a later
search on an alert that was open.

A repeat takes none of the three places a person has in ten minutes.

### 4. Order of the checks

Signature, consent, settings period, the parent's switches and the preview permission come first, for a repeat too.
After a withdrawal a repeat gets 428 and never the stored answer.

### 5. Replies

- **Unfinished, or the server failed: 503 `try_again`** with `Retry-After`. Never "not flagged". In a batch one such item
  makes the whole reply a 503, which phones already answer by keeping the batch. The finished items get their stored
  answers next time.
- **An ID that belongs to other content: `event_id_reused`** (409, or the reason of the item in a batch). The phone must
  not lose the item for that: **it gives the item a new ID, once, and sends it again.**
- The result of a repeat carries `repeated: true` in a batch and for a search. The reply to a single message doesn't.

### 6. Lifetime

Eight days, as in ADR-0068: one day longer than a phone keeps anything it still has to send. Receipts also go with the
phone and with the child. A repeat after that is a new item. The two numbers belong together: a test on the server pins
the 8 days, and the phone's half gets one for its limit. If the phone's limit is shorter, this one gets shorter too.

## Alternatives considered

- **One transaction around the check.** It would hold a database connection for up to 25 seconds per message.
- **A receipt without a claim, written with the event.** Two requests at once would both ask the AI, and the second would
  fail only at the end.
- **Recognising a repeat by its words.** Two real messages with the same words would become one.
- **Answering "not flagged" while the first request runs.** The phone would delete an item nobody has judged.

## Consequences

- A repeat whose alert was still owed is checked by the AI once more in `/scan`, although its first verdict counts. That
  happens only after a stop between two writes.
- If more than 100 events of one alert follow in that same gap, the event can be counted once more. The alert is never
  lost.
- An item whose check always fails is retried until the phone's own limit.
- The same delivery can be sent twice, when the server stopped after the push and before the marker. The parent app
  knows a delivery by its ID.
- If more than 20 newer notices follow on the alert in that gap, the push isn't made up for. The event is still counted.
- Two more writes for each item with an ID.

## The phone's half (not built)

- One ID per waiting row, made in the transaction that saves the row.
- `event_id_reused`: a new ID once, then an ordinary refusal.
- After a few 503 replies the phone sends the items of a batch one by one and puts the failing one aside, so one item the
  server can never store doesn't hold up the rest (Ahmed, #2245).
- Searches are kept in memory today and are lost after a few retries. They need a queue of their own; its limits are
  Karim's decision.
