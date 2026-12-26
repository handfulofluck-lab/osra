# ADR-0097 — The sender's name leaves an alert after 90 days

- **Status:** proposed.
- **Date:** 2026-12-26
- **Deciders:** Karim (26 December 2026, #2378: "Delete names after 90 days"; 12 months had been recommended). Claude
  wrote the design.
- **Related:** #2378, #1377, #2297, ADR-0013 (retention and erasure), ADR-0028 decision 5 (locations in alerts).

## Context

A flagged message is deleted after 90 days. The alert about it stays for up to 12 months, and it kept the name or number
of the person who wrote, who is often another child and never agreed to anything.

Where an alert holds it, read in the code:

| Alert | Places |
|---|---|
| Message alert (`social_concern`, `gaming_chat`) | `body` while it is about one message, `metadata.contact`, `metadata.bodyParams.contact`, `metadata.contactKey` (a keyed digest of the name) |
| Unknown number (`unknown_contact`, written by the Android app) | `body`, `metadata.contact` |

Not there: `title` and `dedupeKey` of these alerts, the ten-minute summary (it changes the same alert and names nobody),
alerts about searches, and the notification on the phone.

## Decision

1. **90 days after its last message, the name goes** from all of these places, in the nightly run. App, kind, level,
   times, count and read state stay.
2. **The last message counts, not the first** (`lastActivityAt`). A parent never loses a name they were told a week ago.
3. **The period is fixed.** `RETENTION_DAYS` can shorten it and never extend it. The same now holds for the message
   itself (`SocialEvent`) and for calls and text messages in the activity log. The app's privacy page shows this period.
4. **The text is written anew, not searched for the name.** It becomes the text that an alert without a name has
   already, so no older wording can keep a name. No screen gets a new text.
5. **The database removes the keys itself**, page by page like the locations (#2297), and checks the date again in the
   same statement. A review made at the same moment is kept, and an alert that gets a new message keeps its name.
6. **"Not concerning" stays.** `SocialSenderMute` holds only the keyed digest of the sender, and it is the parent's own
   setting: without it the alerts they switched off would start again. For a business sender it lasts until the parent
   undoes it, for a person seven days and only for the same words. After 90 days no alert holds that digest any more.

## Alternatives

- *12 months, like the alert.* Recommended first and not chosen.
- *Delete the whole alert after 90 days.* The parent would lose the record that something happened.
- *Replace the name inside the text.* A name can contain anything, also the sentence itself, and older alerts have other
  wordings.

## Consequences

- An old alert no longer says who wrote. A parent who needs that later has to note it in time.
- The nightly run comes once a day, so a name can stay up to a day longer, and 14 days more in the backups.
- An alert that is written back whole at the moment of the run (the messages around it arriving late) can get its name
  back. The next night removes it again.
- **Open:** an alert about a flagged YouTube video holds the channel's name and the beginning of the video's title for 12
  months. That is not the sender of a message, so this change leaves it.
- **Open:** a "Not concerning" for a person has no effect after seven days, but its row (two digests, no name, no text)
  stays until the child is deleted. Nothing reads it any more, so it could go.
