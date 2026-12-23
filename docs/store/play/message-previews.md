# Google Play text for message previews (ADR-0076), waiting

**Do not paste any of this yet.** The apps on Google Play do not read notifications today, and
[store-listing-text.md](store-listing-text.md) and [data-safety.md](data-safety.md) are right to say so. This file
holds the changes for the first release that carries the optional check of incoming message previews (#1981).

They go into those two files, and into Play Console, only after all of this:

1. Karim accepts the evaluation result.
2. The lawyer has signed the legal texts.
3. The release really contains the feature, and the device tests on that build have passed.
4. Karim approves the changed Data safety form, and separately sending the build to Google.

The feature is not offered in the United States. Whether it can be offered in Pakistan is a question for the lawyer.

## 1. Store listing, English draft

The Language Bureaus edit this English and write the Arabic and French. Counts are for the whole field after the
change, against `store-listing-text.md` on main on 23 December 2026. The limit is 4000.

### 1A. Parent app (3396 of 4000)

Add after "Chat safety alerts":

```
• Message previews (optional, off at first): OSRA can also check the preview text of incoming messages in notifications from the chat and social apps you choose. It sees only what the notification shows, so it misses muted chats, hidden previews, photos and voice notes.
```

Replace "It does not read SMS, call logs or the content of notifications." with:

```
It does not read SMS or call logs. It reads message previews in notifications only if you turn that on.
```

### 1C. Child agent (3965 of 4000)

Add after the bullet about messages shown on screen:

```
• only if the parent turns it on, message previews in notifications from the chat and social apps the parent chooses. They are checked and masked in the same way. The sender’s name or number is sent unmasked;
```

Replace "It does not read SMS, call logs or the content of notifications, and it does not record the screen or use
the microphone." with:

```
It does not read SMS, call logs or other notifications, record the screen or use the microphone.
```

Add under "WHAT IT USES ON THE PHONE":

```
• Notification access (optional): only for message previews. OSRA explains this on a separate screen first.
```

**Room.** The French child text (1F) has 3900 characters today and the Arabic one (1D) 3632. The French Bureau has to
shorten something else to fit this in.

## 2. Data safety form, OSRA Kids

No new data type. The two types below are already declared as collected, not shared, for app functionality. What
changes is where the data comes from.

| Data type | What to add to the row |
|---|---|
| **Messages: Other in-app messages** | A second source, off until a parent turns it on: the preview text of incoming messages in notifications from the apps the parent chose. It needs a family switch, a switch for each app, parental consent, a notice shown on the phone and Android's notification access. Masked on the phone before it is stored. The server keeps only a flagged excerpt, as for text on screen. |
| **Contacts** | The sender's name or number shown in that notification goes with the preview, unmasked. No unknown-contact alert comes from previews. |

These answers stay **No**: SMS and MMS, emails, call logs, photos and videos, audio, files. The Play edition drops
notifications from every app outside the list, and calls, before it reads any text.

The parent app's answers do not change. It only gains the switches.

## 3. What each edition does

| | OSRA Kids from Google Play | OSRA Kids Full |
|---|---|---|
| Incoming message previews | Off. A parent turns on the family switch and each app | As today, under the existing per-app monitoring switch |
| Messages the child sends | Not from notifications | Not changed by this work |
| Text shown on screen | As today | As today |
| SMS, call log, WhatsApp calls | No | As today |
| When the parent turns it off | Reading stops, previews waiting on the phone are deleted | As today |
| Messages that arrive while the phone cannot reach OSRA | Not read, and not fetched later | As today |

**What a preview cannot show.** Nothing is checked when the chat is muted or archived, when the app hides its previews,
when Android shows only "3 new messages", or for photos, videos and voice notes. No text may promise complete chat
coverage.

## 4. Still open

- **Languages.** Karim chose all seven for launch. What the store and help texts say about differences between them is
  set by the lead. This draft says nothing about it.
- **"asks for agreement first"** in the current child listing. Karim's rule is that a tap on the child's phone never
  counts as the child's agreement, so the Bureaus should look at that sentence too.
- **App count.** `data-safety.md` says 12 apps. The code has 14 (`MonitoredApps.kt`), with Facebook and Facebook Lite.
- **Play Console.** Whether Google asks for a separate declaration about notification access is checked in the Console
  when the build is prepared.
- **Names of the apps.** ADR-0076 item 1 wants each app named in the listing. All 14 names do not fit in the 35
  characters left in 1C. Either the Bureau shortens something, or the listing keeps "such as" and the notice on the
  child's phone names all 14, as it does in #2020.
