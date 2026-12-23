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

These are the two whole fields after the change, so nobody has to join pieces. They follow the lead's rulings on #2046
(23 December 2026): all fourteen apps are named once, and one sentence says that the check differs between languages.
The base is `store-listing-text.md` on main on that day. If that text changes first, count again. The limit is 4000.

The Language Bureaus check this English and write the Arabic and French.

### 1A. Parent app, full description (3508 of 4000)

```
OSRA is a parental control app for families. Use it on your phone to set rules for your child's Android phone and see how they are doing. It works with OSRA Kids, which you install on your child's phone.

OSRA is made only for parents and legal guardians supervising their own children. Do not install it on anyone else's phone.

WHAT YOU CAN DO
• Screen time: daily and weekend limits, bedtime and school hours, and routines that allow or block apps at set times.
• Apps: block an app or give it its own daily limit. Your child can ask for access from the block screen, and you are alerted when a new app is installed.
• Web filter: block site categories and single sites, and turn on SafeSearch and YouTube Restricted Mode. Filtering runs on your child's phone.
• Commands: pause the internet or the phone, lock it, make it ring, give bonus time, or warn that it will lock in a few minutes.
• Location: see your child's phone on a map, ask for a fresh location, and get an alert when they arrive at or leave places you save.
• Chat safety alerts: in WhatsApp (and WhatsApp Business), Instagram, TikTok, Snapchat, X, Discord, Roblox, LINE, YouTube, Telegram, Reddit, Messenger, Facebook and Facebook Lite, unless you turn them off, OSRA checks messages and other text shown on your child's screen (such as posts, comments and video titles) for warning signs such as self-harm, bullying or grooming. You get an alert, and flagged excerpts are kept encrypted for you to review. The check can miss messages and can be wrong, and how much it catches differs between languages. (OSRA is not affiliated with these companies.)
• Message previews (optional, off at first): OSRA can also check the preview text of incoming messages in notifications from the apps named above that you choose. It sees only what the notification shows, so it misses muted chats, hidden previews, photos and voice notes.
• Searches: OSRA checks what your child searches for in browsers, YouTube, the Google app and some chat and social apps (unless you turn them off). If you turn on "Searches in other apps", it also covers apps such as games, video, music and shopping. It never covers maps, banking, health or helpline apps.
• SOS: your child can send you an SOS alert from a quick-settings tile.
• Protection alerts: you are told if protection is switched off or the app is tampered with, and you can set a parent PIN to protect the option to turn off protection in OSRA Kids.
• Reports: app-usage reports and an optional daily or weekly email summary.
• Family: invite a co-parent or guardian. You can turn on two-step verification for your account.
• In seven languages: English, Arabic, Turkish, Urdu, Indonesian, Malay and French.

WHAT OSRA DOES NOT DO ON GOOGLE PLAY
• It does not read SMS or call logs. It reads message previews in notifications only if you turn that on.
• This child app is for Android. The iPhone child app works differently, through Apple's Screen Time, and does less (see the privacy policy).
• It does not hide. Your child sees the OSRA icon and a notification on their phone while OSRA Kids is running.

PRIVACY
• You confirm that you are the child's parent or guardian before adding them. You can withdraw consent at any time, and monitoring pauses.
• Family data is stored in the European Union. Location history is deleted after 30 days.
• Chat text that raises no concern is not kept on our servers. It may wait on your child's phone for a short time until it has been checked.
• OSRA shows no ads.
```

### 1C. Child agent, full description (3874 of 4000)

```
OSRA Kids is the part of OSRA that runs on your child's Android phone. A parent or legal guardian installs it, pairs it with the OSRA parent app by scanning a QR code, and sets the rules from their own phone. It is made only for parents supervising their own children.

THIS IS A MONITORING APP
Once it is set up, OSRA Kids sends the following to the parent's OSRA account:
• the phone's location, also while the app is closed, so the parent can locate the phone and get place alerts;
• which apps are used and for how long, and the list of installed apps;
• messages and other text shown on screen (including posts, comments and video titles) in WhatsApp (and WhatsApp Business), Instagram, TikTok, Snapchat, X, Discord, Roblox, LINE, YouTube, Telegram, Reddit, Messenger, Facebook and Facebook Lite, unless the parent turns them off (OSRA is not affiliated with these companies). It is checked for warning signs such as self-harm, bullying or grooming. Phone numbers and email addresses in formats OSRA Kids recognises inside text are masked on the phone before sending; if the chat shows the other person’s name or number, OSRA Kids sends it unmasked to help the parent identify the conversation. Only flagged excerpts are kept on our servers, encrypted. The check can miss messages and can be wrong, and how much it catches differs between languages. Messages may wait on the phone for a short time until they have been checked;
• only if the parent turns it on: message previews in notifications from the apps named above that the parent chooses. They are checked and masked in the same way, and the sender’s name or number is sent unmasked;
• search queries in browsers, YouTube, the Google app and some chat and social apps (unless the parent turns them off), and, when the parent turns on "Searches in other apps", in reviewed apps such as games, video, music and shopping apps. Maps and navigation, banking and finance, health and medical, and crisis or helpline apps are never checked. Phone numbers and email addresses in formats OSRA Kids recognises are masked on the phone before sending, and a preview of each collected query is kept encrypted for the parent to review;
• alerts: SOS, access requests, new app installs, attempts to reach a blocked site or a help or crisis service (with the service's name), and attempts to switch protection off.

It does not read SMS, call logs or other notifications, record the screen or use the microphone. The camera is used only to scan the pairing QR code.

WHAT IT USES ON THE PHONE
• Accessibility service: to block apps, apply limits and bedtime, show the lock screen, guard the settings that would switch OSRA off, read the web address in the browser to block unsafe pages, read on-screen text in the apps named above and check searches as described above. OSRA explains this on a separate screen before it is turned on.
• Notification access (optional): only for message previews. OSRA explains this on a separate screen first.
• VPN (on the phone only): filters websites by address on the phone itself. In this release the names of the websites your child visits are not sent to OSRA; if that changes, this listing and our privacy notice will say so before it happens.
• Device admin: lets the parent lock the phone and helps prevent removal. When set, the parent PIN protects the in-app option to turn off protection.
• Location "allow all the time", usage access and display over other apps.

OSRA is always visible. Its icon stays in the app list, and a notification is shown whenever it is running.

SOS: the child can send an SOS alert to their parent from a quick-settings tile.

Needs the OSRA parent app and an OSRA account. Android 8.0 or later.

If this is your phone: your parent or guardian set up OSRA to help keep you safe. You can always see that it is running. If you have questions, talk to them.
```

**Room.** The French child text (1F) has 3900 characters today and the Arabic one (1D) 3632. In 1C the Accessibility
bullet no longer repeats the bullets on messages and searches. The French and Arabic can be shortened the same way.

**Parent help.** This sentence also goes beside the preview switches, in all seven languages: "The check can miss messages and can be wrong, and how much it catches differs between languages."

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

- **App names.** Codex checks whether Google's metadata rule allows fourteen app names in one sentence. If not, the
  names stay on the notice on the child's phone, and ADR-0076 needs a change.
- **App count.** `data-safety.md` says 12 apps. It becomes 14 in Codex's Data safety draft, with Facebook and Facebook
  Lite.
- **Languages.** The lead looks at the sentence about languages again with the last evaluation before launch.
- **Play Console.** Whether Google asks for a separate declaration about notification access is checked in the Console
  when the build is prepared.
