# ADR-0081 — "Ask for help" messages have their own table, never an alert

- **Status:** proposed. Switched off by default.
- **Date:** 2026-12-23
- **Deciders:** Karim (the feature, 30 days), Ahmed (owners and co-parents only, no AI, messages before pictures).
  Claude drafted it from the design on #2031.
- **Related:** #2031, ADR-0006 (snippet vault), ADR-0011 (parent notifications), ADR-0013 (retention and erasure),
  ADR-0014 (signing and family roles), #410 (content-free push).
- **Scope:** messages only. Pictures need a written legal answer first and a record of their own.

## Context

On iPhone a child can write to the parents from OSRA Kids. The child sees the names of the people who will read the
message before sending it. The obvious home is an alert with the text in its body. An alert, however, is kept for 12
months, is readable by a guardian who holds `alerts`, travels in live events to every open Parent app, and is copied
into lists, digests and exports. Each of those would break something the child was told.

## Decision

1. **A table of its own, `help_requests`.** No `Alert` row, no live event, no digest entry.
2. **`recipientIds` is fixed at send time** to the owner and co-parents. A read needs the parent to be in that list
   *and* to be an owner or co-parent of the family at that moment, read from the database and not from the token.
   A co-parent who joins later can't read older messages.
3. **The phone returns `recipientsKey`,** a hash of the ids and names it was shown. If the people changed, the server
   answers `409 recipients_changed` and stores nothing.
4. **Encrypted in the snippet vault.** Push is the content-free wake. The email names the child and has no message.
5. **Deleting is a real delete** by the child, by a parent, with the child or family, or after 30 days. An expired row
   is refused on read at once and removed by the next run of its own half-hourly job, also with the feature switched
   off. A row expires two hours before the 30 days are over, so one failed run does not keep it longer. In production
   the first failed run raises an alarm, and so does an hour without a completed one.
6. **The numbers are constants, agreed by Karim on 23 Dec 2026:** 500 characters, 5 requests an hour and 20 a day per
   child, 30 days. SOS is not counted. A new number is a code change that names a new decision.
7. **Switching off stops sending only.** Reading, deleting and taking back keep working.

8. **`GET /v1/alerts?ack=false` carries `meta.helpRequests: true`** when this parent has a message to read. A woken
   phone then reads the list; otherwise a wake stays one request. The push itself stays content-free.

## Alternatives considered

| Alternative | Why rejected |
|---|---|
| An alert with a new category | 12 months, guardians, live events and digests, as above. Each path would need its own exception, and one forgotten path leaks a child's words |
| An alert that only points to the message | Still tells a guardian that the child asked for help, and outlives the message |
| Send later when the phone is back online | The child chooses each time. SOS is the feature that retries |
| Let the AI score the message | The child already chose to tell a parent, and a low score could make it look less serious |

## Consequences

- **Positive:** one small set of routes decides who can read, and it is easy to test.
- **Negative:** the Parent app needs its own list and its own read on a wake. Until it has that, a push on Android
  shows nothing, so the switch must stay off until the Parent app part has shipped.
- **Negative:** the Parent app does not update live when a message is taken back. The next read is refused.
- **Negative:** the family's push mute and a parent's own notification levels apply, as for ordinary alerts. The email
  is still sent.
- **Limit:** not end-to-end encrypted. The server holds the key. Database backups keep a deleted message for up to 14
  days, as the privacy policy says for all data.
