# ADR-0094 — What waits on a child's Android phone is kept for seven days, also during a pause

- **Status:** proposed. The limits are Karim's decision; the form of this record is up for review. Nothing here is built
  with it.
- **Date:** 2026-12-26
- **Deciders:** Karim on the limits ("7 days for everything", 26 Dec 2026, #617); Ahmed and Claude (lead) on what a pause
  does; Claude (offline data) wrote it down.
- **Supersedes in part:** [ADR-0068](0068-android-durable-activity-queue.md) §2.4, "428 purges the queue", and the same
  words in its §7: a 428 alone no longer deletes. Everything else there stays.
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
   service, and in the Full edition calls and texts. The number stands in one place in the app, and every kind uses it. Site
   visits and lock periods keep ADR-0068's seven days less one minute, because the server refuses them at seven days.
   This list is complete. A kind that isn't on it and is to wait on the phone in future has to be added here and in the
   legal texts first.
2. **It counts from the moment the phone read the item,** also without internet, during a pause and while the phone is
   off. Nothing starts it again: not a pause, not a failed try, not a restart.
3. **A changed date doesn't move it.** Age is measured on a clock that the phone's date can't move while OSRA runs. The app
   stores how far that clock has come together with the phone's date, and again whenever the date is changed. After a
   restart it adds the time that the date says has passed, and never less than the time since the start.
4. **At most 2,000 messages and 2,000 searches wait.** When one of the two is full, the oldest item of the chat with the
   most waiting items goes first, so one busy chat can't push out the others. Searches have no chat, there the oldest
   goes. The phone counts what it dropped, without content.
5. **What ends the waiting early.** Everything that waits is deleted at once when the server says that protection has ended
   for good (`endKind: "final"`), when the phone is unpaired, and when it is paired again.
6. **A pause deletes nothing.** Every other stop is a pause: `endKind: "pause"`, a 428 without the mark, and any word the
   phone doesn't know. If the word `final` comes later, decision 5 applies then.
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

- **Good:** a phone that comes back within a week has lost nothing within the limits of decision 4, and a passing problem
  with a payment no longer leaves a hole.
- **Cost:** a child's messages lie on the phone for up to seven days instead of two. They stay in the app's own storage,
  outside phone backups, and are deleted as decision 5 says.
- **Cost:** the phone can only follow a withdrawal once it hears of it. A phone that is offline keeps the items until then,
  for seven days at most.
- **Cost:** a message that is days old can still raise an alert. What the alert says about the time isn't
  changed here.
- **Cost:** places, calls, texts and app use have a limit in time but none in number.
- **Known limit:** if the date is changed while OSRA isn't running and the phone then restarts, the time in between is
  measured with the wrong date. Items can then go too early, or stay longer by the time the phone was off.
- **Condition for release:** no family outside the team gets a build with these seven days before version 4 of the legal
  texts, which names them, is signed and online. The team's own test phones may.
- **Not covered:** the iPhone, Windows and Mac apps.

## Evidence

Nothing is built yet. The change that builds it has to show, for each kind:

| # | Case | Expected |
|---|---|---|
| 1 | read 6 days 23 hours ago | sent |
| 2 | read 7 days 1 hour ago | deleted, never sent |
| 3 | rows 1 and 2 with a restart in between | the same |
| 4 | rows 1 and 2 with the date set a month ahead, and a month back | the same |
| 5 | a pause of 2 days, then protection again | sent, and still deleted at 7 days |
| 6 | a pause, then `final` | deleted at once |
| 7 | an unknown word | kept, nothing sent |
| 8 | new pairing | deleted, never sent |
| 9 | 1,990 messages in one chat and 10 in others, then 100 more in the first | the 10 are all still there, 100 counted as dropped |
| 10 | a new message, place or search during a pause | not stored |
| 11 | a pause begins while the phone is locked | the period ends with the pause, none is opened during it |
| 12 | permission withdrawn and given again without the phone knowing | the server refuses the item, the phone deletes it |
