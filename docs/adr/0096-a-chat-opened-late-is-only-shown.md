# ADR-0096 — A chat that is opened late is shown and doesn't notify again

- **Status:** proposed.
- **Date:** 2026-12-26
- **Deciders:** Karim (26 December 2026: "No, only show it"). Claude built it; the conditions were agreed with Ahmed.
- **Related:** #1430, #1981, ADR-0091 (up to three notifications per person), ADR-0073 (one record for each message).

## Context

OSRA Kids reads a message from its notification, and again when the child opens the chat. The phone remembers a message
for 30 minutes and leaves out the second read. A child who opens the chat hours later causes a second alert for a message
the parent was told about long ago.

In an open chat a line has words and a name, but often no reliable time. "ok" from Lina at noon and "ok" from Lina at six
can be one message or two. The phone can't tell, so it can't decide alone that a message needs no notification.

## Decision

1. **The phone says when it isn't sure.** `maybeReadWithinMs` on a line of an open chat means: I may have read this
   before, but it is at most this old. The limit is the last time the chat was read without the line. When the phone knows
   no such moment, the limit is 48 hours before it read the line. The phone sends it only where it can count the lines of a chat, which today is WhatsApp. In other apps
   it can't tell whether a line just arrived, so the line has no mark; for these see 8. The phone leaves nothing out.
2. **The server decides, from what it stored itself.** The line is only shown when the server finds the first message (same
   child, app, copy of the app and name, same `templateHash`), not older than 48 hours, with an alert that still
   exists, and the first message isn't older than the limit the phone named, with one minute of tolerance. When it is known
   for both who wrote them, the child or somebody else, and it differs, they are two messages.
   **What counts is when the phone read a message, not when it reached the server.** The phone sends with every message
   how long ago it read it (`capturedAgoMs`), and the server keeps that time (`capturedAt`). Without it the time of
   storing counts. When both times are known, a message that was read more than a minute later than the line can't be the
   earlier reading of it, and the line notifies.
3. **Only shown** means: the line goes into that alert with its own time and words, and the alert is unread again and moves
   to the top. No notification goes out and no summary is started. It takes none of the person's three places and moves
   no ten minutes. `maybeRepeatEventIds` in the alert names such lines, so that the Parent app can say
   "OSRA may have already told you about this message."
4. **It still notifies** when the first message or its alert isn't found, when this read is more serious than the first,
   and when anything goes wrong while looking.
5. **Danger to life** is only shown while the first alert is unread. Once a parent has reviewed that alert, it notifies.
6. A line that was itself only shown is not a first message. The 48 hours never start again.
7. A muted sender and a second upload of the same item are handled before this rule, as before.
8. **Every other app (#2549, 29 December).** There the phone can't mark a line, so the server uses what it told: a
   concerning message that came by notification can stand for **one** line of the open chat, once and for 48 hours. The
   line is only shown when the phone and its pairing, the app, the copy of the app, the name and the words are the same.
   The name is compared letter by letter and must be a real one: no name, "unknown" or a hidden number never matches. A
   line the child wrote never uses it, and a line written later than the message was read notifies. Points 2 to 6 hold
   here too. A line from a notification always notifies. The app decides which rule holds: an age that a phone sends for a
   line of another app is ignored.
9. **A message that may be older.** A line of an open chat without a time of its own is shown with the time it was read,
   but it can be much older. `maybeOlderEventIds` in the alert names such lines, so that the alert's own page can say
   "The message itself may be older." A line that WhatsApp's chat shows to have arrived at most ten minutes before the
   reading isn't named. Other apps can't tell, so there every line of an open chat is named. The notification says
   nothing about it (Karim, 31 December 2026).

## Alternatives

- *Leave the line out on the phone for 48 hours.* A new message with the same words would be lost.
- *Notify again.* Karim decided against it.
- *The phone remembers for 48 hours what it read, and sends that time.* Android ends the app often, and then the
  chat notifies again. It would also keep a longer record on the phone.

## Consequences

- **The price.** When the first message is told at 10:00 and the chat is opened at 11:00, the phone can't tell the line of
  10:00 from a second line of 10:55 with the same words. If the notification of the second one was read, it notifies as
  always. If not, it makes no sound: it stands in the alert, which is unread again and carries its time. Notifying in every
  unsure case would notify for nearly every chat that is opened late, which is what Karim decided against.
- **Groups.** A notification names the person who wrote, an open chat shows the phone only the name of the group. The two
  names differ, so a group that is opened late notifies again, as before. Where both readings carry only the name of the
  group, two people who wrote the same words count as one: the second line is shown and doesn't notify.
- **Known limits in other apps than WhatsApp.** When somebody sends exactly the same words again within 48 hours and the
  phone gets no new notification for it, OSRA shows the message in the alert but doesn't ring again. The same when two
  contacts with the same name send the same words, or when the child writes them back and the phone can't tell who wrote
  the line. And it notifies twice when the phone takes another name from the open chat than the notification had.
- The parent sees each line with the time it was written, when the app gave one (`messageAt`, kept as `writtenAt`), and
  otherwise with the time it was read. A time of writing after the reading, or more than 7 days before it, is not
  believed. The two times of reading are sent as "how long ago", so a wrong or changed clock
  on the phone doesn't matter.
- An older server ignores the fields and notifies. An older phone never sends it. An older Parent app shows the line in
  the alert like any other.
- New in the database: the time a flagged message was read, and the ids of these lines in the alert, the last 25.
