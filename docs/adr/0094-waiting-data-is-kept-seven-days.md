# ADR-0094 — What waits on a child's Android phone is kept for seven days, also during a pause

- **Status:** proposed. The limits are Karim's decision; the form of this record is up for review. Nothing here is built
  with it.
- **Date:** 2026-12-26
- **Deciders:** Karim on the limits ("7 days for everything", 26 Dec 2026, #617); Ahmed and Claude (lead) on what a pause
  does; Claude (offline data) wrote it down.
- **Supersedes in part:** [ADR-0068](0068-android-durable-activity-queue.md), §2.4 "428 purges the queue": a 428 alone no
  longer deletes. In its §7, a 428 therefore drops out of the list of purges that aren't counted as gaps, because it no
  longer purges. Everything else there stays, also the cutoff of site visits and lock periods (§1.3, §2.5, §9).
- **Adds to:** [ADR-0008](0008-parental-consent-lifecycle-and-revocation.md), which isn't edited. It says that collection
  stops when protection stops, and since its amendment of 24 Dec the phone is told whether that is the end or a pause. It
  doesn't say what happens to data that was read before a pause and hasn't been sent.
- **Related:** #1900, #1912, #1603, #1729.

## Context

A child's phone can be offline for days, and OSRA can be paused for a family for a reason that passes, such as a failed
payment. What the phone read before that was read with permission. If it is deleted, the parent sees a gap, or a wrong
number: a day with 20 minutes of screen time that really had three hours.

Keeping it has a price. It is a child's data, it lies on the phone longer than before, and a parent who withdraws
permission must be able to rely on it being gone. Until now each kind had its own rule: messages waited for 48 hours,
others had no limit in time, and most were deleted at every pause.

## Decision

1. **One limit: seven days, for everything that waits.** Messages, searches, places, app use, the alert about a help
   service, and in the Full edition calls and texts. The number stands in one place in the app, and every kind uses it. An
   item goes out while it is younger than 604,800 seconds. At exactly 604,800 it is deleted.
   - **Site visits and lock periods** keep the cutoff of ADR-0068, 60 seconds earlier, because the server refuses them at
     seven days: at 604,740 seconds they are expired.
   - The app looks at the age again right before each request. What has become too old is left out of it, also when
     deleting it fails.
   - This list is complete. A kind that isn't on it and is to wait in future has to be added here and in the legal texts
     first.
2. **It counts from the moment the phone read the item,** also without internet, during a pause and while the phone is
   off. Nothing starts it again: not a pause, not a failed try, not a restart.
3. **A changed date doesn't move it while the phone stays on.** Age is measured on a waiting clock, not on the date:
   - While the phone is on, it goes forward with the phone's running clock, which also counts in standby. A restart of the
     app alone changes nothing.
   - A restart of the phone sets the running clock to zero. The app then takes the last saved value and adds, once, the
     time that the date says has passed until its first look after the restart. That is at least the time since the phone
     started, and never less than zero. From that look on only the running clock counts, so no time is added twice.
   - The value is saved together with the date when the date is changed, and every few minutes.
   - It is only for the age. It is never shown and never sent. The time when a message was written is a value of its own.
4. **At most 2,000 messages and 2,000 searches wait,** each counted by itself.
   - **Messages:** the new one is stored first. If there are then more than 2,000, the oldest of the chat with the most goes,
     in the same transaction, so one busy chat can't push out the others. Between equally full chats, the one whose
     oldest message was read first gives way, and after that the lower id.
   - **Searches:** the oldest goes, and after that the lower id.
   - **Places:** 25,000, the oldest goes. A phone that moves without a break for seven days makes 20,160, less than 1 MB. This
     is a stop for faults, proposed by Ahmed and the lead. **It is a limit, so it is built only after Karim's yes.**
   - The phone counts what it dropped, without content.
5. **What ends the waiting early.** Everything that waits is deleted, and nothing of it is sent, as soon as the phone hears
   that protection has ended for good (`endKind: "final"`), when it is unpaired, and when it is paired again. If a parent
   switches one kind off, what waits of that kind is deleted as soon as the phone hears of it.
   The server asks the app's switch for every message too, before the check and again before a
   flagged result is stored or reported. It refuses a message of an app that is off for good, so the phone deletes it
   instead of trying for seven days. The server can't recognise a message read before the switch went off that arrives
   after it is on again. If the phone was offline for both changes, it doesn't know of the "off" either and sends it.
   A switch that is off stays off for what was read before, also when it goes on again and the app restarts. If neither
   the phone's note of it nor the deletion nor the new settings can be stored, and the app ends at that moment, the phone
   can't know it any more.
   While the stored settings can't be read, nothing goes out and they are not replaced. Open point: if they can be read but
   not understood, they count as none, and a note in them is lost.
   Only settings that arrive while protection is on count for that. During a pause the server may show every kind as off,
   and that is no parent's choice.
6. **A pause by itself deletes nothing.** Every other stop is a pause: `endKind: "pause"`, a 428 without the mark, and any
   word the phone doesn't know. The seven days go on, so an item that reaches them during the pause is deleted then. If the
   word `final` comes later, decision 5 applies.
7. **During a pause nothing new of these kinds is read or stored,** and nothing of them is sent. This holds from the moment
   the phone hears of the pause. A phone that is offline can't know it yet and goes on as before. A lock period that runs
   when the pause begins ends at that moment for the report, and no new one is opened. SOS, protection alerts and the
   phone's technical check-in are not covered by this record and stay as they are.
8. **After a pause nothing goes out before the server has said that protection is on again.** Each item names the settings
   period it was read in. The server refuses an item of an ended period, and the phone then deletes it.

## Reasoning

- **Seven days** is the server's own limit for activity events (ADR-0068). Its receipts, which make sure that a message,
  search, site visit or lock period sent twice counts once, live for eight days (ADR-0068, ADR-0089), so they still cover
  an item that is sent on its last day.
- **One rule instead of five** can be explained in one sentence in the privacy policy and in the child's notice, and
  tested once for each kind.
- **Unknown means pause,** because deleting can't be taken back. Nothing leaves the phone meanwhile, and the seven days go
  on.

## Alternatives considered

- **Keep 48 hours for messages.** A weekend without internet is already longer.
- **Delete at every pause, as before.** Simple, and the parent pays for a failed payment with a hole in the history.
- **No limit in time for places and app use.** A child's data would lie on a lost phone without an end.
- **Longer than seven days.** The server would refuse part of it, and its receipts would no longer cover a repeat.
- **Use the phone's date alone.** One change of the date would delete everything, or keep it for ever.
- **When full, drop the oldest item of all.** One busy group chat would push out the one message from a stranger.

## Consequences

- **Good:** a phone that comes back in time still sends what it collected, up to the numbers of decision 4 and the cutoffs
  of decision 1. A passing problem with a payment no longer leaves a hole.
- **Cost:** a child's messages lie on the phone for up to seven days instead of two. They stay in the app's own storage,
  outside phone backups, and are deleted as decision 5 says.
- **Cost:** the phone can only follow a withdrawal once it hears of it. A phone that is offline keeps the items until then,
  for seven days at most.
- **Cost:** a message that is days old can still raise an alert, and more often than with two days. A parent must not read
  last Sunday's danger as today's. So the alert has to show when the message was written, if the phone knows it. If only
  the moment of reading is known, it says so ("Read by OSRA"), and if neither is known, the time shown is named as the
  time of recording. **No change on main does that yet.** It comes as its own change, on the phone (send the time) and on
  the server (store and show it).
- **Cost:** calls, texts and app use have a limit in time but none in number.
- **Cost:** after a week offline a phone sends a lot: a week of moving is 41 requests of up to 500 places. So the seven days
  for places go into a build only together with the sending in parts.
- **Known limit:** if the date is changed while OSRA isn't running and the phone then restarts, or if the phone loses its
  date in the restart, the time around that restart is measured wrongly. Items can go too early, or stay longer by the
  time the phone was off. The server still refuses items of an ended period.
- **Conditions for release:** no family outside the team gets a build with these seven days before version 4 of the legal
  texts, which names them, is signed and online, and before an alert shows when its message was written. The team's own
  test phones may.
- **Not covered:** the iPhone, Windows and Mac apps.

## Evidence

Nothing is built yet. The change that builds it has to show the rows below for each kind. For site visits and lock periods
the two boundaries of row 3 stand in for those of rows 1 and 2, also in rows 5 and 6:

| # | Case | Expected |
|---|---|---|
| 1 | read 604,799 seconds ago | sent |
| 2 | read 604,800 seconds ago, running or paused | deleted, never sent |
| 3 | a site visit or lock period at 604,739 and at 604,740 seconds | sent, and deleted |
| 4 | one second left, and the request before it takes two seconds | not sent, also when deleting fails |
| 5 | rows 1 and 2 after a restart of the app, and after a restart of the phone | the same, no time counted twice |
| 6 | rows 1 and 2 with the date moved a month ahead or back while the app runs and can save it, also followed by a restart of the phone | the same |
| 7 | the phone loses its date in a restart | the clock doesn't go back |
| 8 | a pause of 2 days, then protection again on day 3 | sent |
| 9 | an item reaches seven days during a pause; protection is back a second later | deleted, not sent |
| 10 | a pause, then `final` | deleted at once |
| 11 | offline, permission ends, online again on day 3 | nothing sent, everything deleted |
| 12 | an unknown word | kept, nothing sent |
| 13 | unpaired without a new pairing; paired again | deleted, never sent |
| 14 | a parent switches one kind off while it waits | that kind deleted, never sent, the others stay |
| 14a | a pause whose settings show every kind as off, also over a restart | nothing deleted, nothing sent, the seven days go on |
| 14b | protection is back and the new settings have one kind off | that kind deleted before anything is sent, the others sent |
| 15 | 1,990 messages in one chat and 10 in others, then 100 more in the first | the 10 are all still there, 100 counted as dropped |
| 16 | two chats with 1,000 each and the same oldest time, then one more in the first | the oldest of the first goes, because the new one counts |
| 17 | chats with 999, 1,000 and 1, then one more in the first | of the two chats with 1,000 the line read earlier goes; read at the same time, the lower id |
| 18 | messages and searches both full, then one more search | the oldest search goes, no message |
| 19 | a new message, place, search or help service visit during a pause | not stored |
| 20 | a pause begins while the phone is locked | the period ends with the pause, none is opened during it |
| 21 | permission withdrawn and given again without the phone knowing | the server refuses the item, the phone deletes it |
