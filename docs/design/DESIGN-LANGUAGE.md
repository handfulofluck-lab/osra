# OSRA design language

How the Parent app and OSRA Kids look and speak. The two themes are Karim's choice of 11 Nov 2026
([ADR-0038](../adr/0038-one-design-language-two-themes.md)): **Calm** for light and **Control room** for dark, the
same language on every platform.

This page describes what is built, checked against the code on 25 Dec 2026. It does not say where things stand on a
screen: the screen itself and its pictures (`apps/parent-app/tool/screen_pictures.sh`) do that. The first version of
this page drew every screen before it was built, and later decisions replaced parts of it. Section 5 lists them, so
that nobody brings the old form back.

## 1. Themes

- The app follows the phone's light or dark setting. In the Parent app, Settings has a choice of light, dark or system.
- A theme changes colours only. It never moves, adds or removes a control.
- `tokens.json` beside this file holds the colours. A screen asks its app's token layer for a role, such as "warning
  text". It never names a colour itself.
- Text has a contrast of at least 4.5:1 on its background, and a picture that carries meaning at least 3:1. A new pair
  is measured before it ships. The one exception is the yellow dot of an alert, which always has its word beside it.
- Status is never shown by colour alone. There is always a word with it.

| | Parent app | OSRA Kids on Android | `tokens.json` |
|---|---|---|---|
| Font | The phone's own font | The phone's own font | IBM Plex Sans |
| Corners of a card | 12 | 18 light, 12 dark | 18 light, 12 dark |
| Corners of a field | 8 | 12 light, 8 dark | 12 light, 8 dark |
| Corners of a dialog or sheet | 16 for a dialog | 26 light, 16 dark | 26 light, 16 dark |
| Height of a main button | 52 | 52 | 52 |
| Light colours | As `tokens.json` for page, card, text and main colour; its own warning, OK and danger colours | Generated from `tokens.json` | |
| Dark colours | The main colour as `tokens.json`; its own page, card and text colours | Generated from `tokens.json` | |

Where an app and `tokens.json` differ, **what is built counts** until somebody decides to change it. Do not "correct"
a screen on the strength of this table alone. The website does use IBM Plex: see [WEBSITE.md](WEBSITE.md).

## 2. Words

- **A time of day follows the phone's own 12 or 24-hour clock**, always with the digits 0 to 9. AM or PM stays on the
  same line as its time.
- A duration of an hour or more reads in hours and minutes: "1 h 52 min". The history of screen
  time and web still counts in minutes.
- A button names its action: "Allow", "Keep blocked", "Pause internet", "Add time". A request from a child is answered
  with "Allow" or "Keep blocked".
- An alert is a sentence with the child's name and the app or place. It never shows an id, a package name, or
  coordinates in place of a name.
- An error says what happened and what to do next.
- Every text is in the translation files, in all seven languages (English, Arabic, French, Indonesian, Malay, Turkish
  and Urdu). A sentence is translated whole, never put together from pieces. The language Bureaus decide the wording.
- Arabic and Urdu run right to left. A chart of time turns with them; a picture that only means "chart" does not.

## 3. Platforms

The colours, the words and the order of actions are the same everywhere. Each platform keeps its own back gesture,
pickers and notifications.

| Surface | Code | Today |
|---|---|---|
| Parent app, Android and iPhone | `apps/parent-app` | Token layer in `lib/theme/app_tokens.dart`; `test/design_system_test.dart` measures contrast |
| OSRA Kids, Android | `apps/child-android` | `OsraTokens.kt` is generated from `tokens.json`; CI fails when they differ |
| OSRA Kids, iPhone | `apps/child-ios` | The system's colours with OSRA's main colour as the accent, also on the button of the blocked-app screen |
| Windows and macOS child | `apps/agent-desktop`, `apps/agent-macos` | Not adopted yet |

A feature that a device cannot do is named in one line that says so. It is not hidden, and it is never drawn as if it
worked.

### A child with an iPhone

Apple gives OSRA no names for the apps on a child's iPhone, and Apple's own usage report cannot leave that phone
(confirmed by Ahmed on #557, 11 Nov 2026).

- Apps are chosen on the child's iPhone, in Apple's picker, and put in groups.
- The Parent app shows each group with its name and its counts, and can block or allow the group. It shows no app names
  for the groups and never an empty list of apps.
- Time used and daily limits read "Not yet available on iPhone".

## 4. When a screen is done

1. It works in both themes and in all seven languages, on a screen 320 wide and at 200 % text, with nothing cut off or
   overlapping. `apps/parent-app/tool/screen_pictures.sh` draws the Parent app this way, and CI fails on a newly cut
   text. The list of texts that are still cut may only get shorter.
2. Its colours come from the token layer.
3. Every control says its name and what it is to a screen reader, and a new control is at least 48 high.
4. A test covers what the parent can do on it.
5. The UI/UX Bureau has seen pictures of it, and the language Bureaus have approved its words.

## 5. Replaced by a later decision

The first version of this page and ADR-0038 say the left column. **The right column counts.**

| First version, 11 Nov 2026 | Now | Decided |
|---|---|---|
| The Lock and Unlock buttons go away | Lock and Pause stay, for a child and for one device | 26 Nov 2026 |
| "Allow" and "Not now" on a request | "Allow" and "Keep blocked" | 26 Nov 2026 |
| Today as a strip from 0 to 24 on Home | No strip on Home | 26 Nov 2026 |
| More time: +15, +30 and +60 | +15, +30, +1 h, +2 h and "Rest of today" | 6 Dec 2026 |
| A duration is never a slider | The daily limit has a slider up to 24 h, and "No limit" | 6 Dec 2026 |
| One long page for a child, without tabs | Four named buttons above the tabs: Screen time, Reports, Search & web safety, Edit rules | 24 Dec 2026, #2108 |
| Every rule saves by itself, no Save button | One page that lists every rule, with one Save | 24 Dec 2026, #2168 |

Never built, and no longer part of the language: IBM Plex in the apps, a different number font in the dark theme, a
wide layout for tablets from 840 px, and a colour for each child.

## 6. Not decided and not built

Ideas from the first version that nobody has decided on. Nothing here is a promise or a task.

- Bedtime on chosen days, and a daily limit for each day of the week.
- Weekend days that follow the family's country (#1202 is about the Android child).
- A strip of the day on Insights that shows use during bedtime.
- "Undo" for five seconds after a switch.
- A search for settings.
