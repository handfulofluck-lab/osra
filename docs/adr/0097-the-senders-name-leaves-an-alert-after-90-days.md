# ADR-0097 — The sender's name leaves an alert after 90 days

- **Status:** proposed.
- **Date:** 2026-12-26
- **Deciders:** Karim (26 December 2026, #2378: "Delete names after 90 days"; 12 months had been recommended). Claude
  wrote the design. The lead added points 7 and 8 the same day.
- **Related:** #2378, #1377, #2297, ADR-0013 (retention and erasure), ADR-0028 decision 5 (locations in alerts).

## Context

A flagged message is deleted after 90 days. The alert about it stays for up to 12 months, and it kept the name or number
of the person who wrote, who is often another child and never agreed to anything.

Where an alert holds it, read in the code:

| Alert | Places |
|---|---|
| Message alert (`social_concern`, `gaming_chat`) | `body` while it is about one message, `metadata.contact`, `metadata.bodyParams.contact`, `metadata.contactKey` (a keyed digest of the name) |
| Unknown number (`unknown_contact`, written by the Android app) | `body`, `metadata.contact` |
| Flagged YouTube video (`ai_concern`) | `title` (start of the video's title), `body`, `metadata.channel`, `metadata.bodyParams.channel`, and `metadata.videoId`, which leads to both |

Not there: `title` of the first two, `dedupeKey` of all three, the ten-minute summary (it changes the same alert and
names nobody), alerts about searches, and the notification on the phone.

## Decision

1. **90 days after its last message, the name goes** from all of these places, in the nightly run. App, kind, level,
   times, count and read state stay.
2. **The last message counts, not the first** (`lastActivityAt`). A parent never loses a name they were told a week ago.
3. **The period is fixed.** `RETENTION_DAYS` can shorten it and never extend it. The same now holds for the message
   itself (`SocialEvent`) and for calls and text messages in the activity log. The app's privacy page shows this period.
4. **The text is written anew, not searched for the name.** It becomes the text that an alert without a name has
   already, so no older wording can keep a name. No screen gets a new text, except for point 10.
5. **The database removes the keys itself**, page by page like the locations (#2297), and checks the date again in the
   same statement. A review made at the same moment is kept, and an alert that gets a new message keeps its name.
6. **"Not concerning" stays.** `SocialSenderMute` holds only the keyed digest of the sender, and it is the parent's own
   setting: without it the alerts they switched off would start again. For a business sender it lasts until the parent
   undoes it, for a person seven days and only for the same words. After 90 days no alert holds that digest any more.
7. **An alert about a flagged video follows the same rule**: channel, title and video id go after 90 days. It then says
   what the Parent app shows for it already: "Concerning content", "A flagged YouTube video was watched."
8. **A "Not concerning" whose seven days are over is deleted in the same nightly run.** Nothing reads it any more. One
   without an end is never deleted there, and a vote at the same moment is kept.
9. **An alert about a help or crisis service no longer says which one after 90 days.** That a child looked for help is
   among the most private things here. Name, topic and id leave the text, the details and `dedupeKey`. The alert then
   says what it says for a service the server doesn't know: "This device tried to connect to a help or crisis service."

   | Place | What happens |
   |---|---|
   | The alert | Cleaned in the nightly run |
   | The family's export | Reads the alerts, so the name is gone there the same night |
   | Notification history in the Parent app, push messages | Never hold it: ids and times only, and a generic text |
   | Weekly summary and reports | Never hold it: they read no alerts |
   | Server log | Never holds it: the kind of alert only |
   | Child's phone and computer | Remember only in memory, for the day, that the alert was sent |
   | Backups | 14 days more |

10. **"A child was removed" never names the child.** The name goes with the child, at once and not after 90 days. The
    server doesn't write it into the alert, and the nightly run takes it out of older ones at any age. The alert says who
    removed a child and that the family list shows who is still there. The email to the other parents still names the
    child, because at that moment they need to know who is no longer protected. The server doesn't store that email.

## What other alerts keep for 12 months

Read in the code on 26 December 2026, besides kind, app, level, times, count and read state. This change leaves all of
it. What doesn't fit the signed legal text gets its own issue.

| Alert | Also kept for 12 months |
|---|---|
| Flagged search | Search engine, kinds of concern, ids of the search records. No words; older rows are cleaned up after 90 days |
| New, installed or removed app | App name and package name |
| Blocked app, time limit | App name, package name, time of each attempt (the last 50); for a child's request the minutes or the app, no free text. |
| Blocked website | With site names off: only the coarse reason and the day. **With site names on: the site's name**, in the attempts and in `dedupeKey`. The visit itself goes after 90 days |
| Suggestive website | Nothing: the alert is deleted after 90 days |
| Helpline page | Nothing: name, topic and id of the helpline go after 90 days (point 9) |
| Place reached or left | **The parent's name for the place**, its radius, the minutes since the last position. No coordinates |
| SOS | Phone model, how long it waited. The location goes after 30 days |
| Protection, setup, restart, PIN, time zone, VPN | Names of the child and of the parent who acted, phone model, times, missing permissions, time zones; the app and screen where protection was bypassed; the name of the VPN connection |
| Child removed | Name of the parent who did it. Not the child's name (point 10) |
| Ring | Id and state of the ring |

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
