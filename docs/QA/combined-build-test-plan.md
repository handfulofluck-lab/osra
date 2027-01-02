# Combined-build test plan (joint test: Karim + Ahmed)

The standing plan for a joint test of one combined build on staging. It replaces the per-night plans of 2 to 4 Dec and carries the corrections and deferred rows from `#1480`. Copy the "Build record" table into the test issue for each build and fill it in; the rows below stay the same from build to build unless a PR changes them.

- **Before this plan:** every pre-flight row of [pre-test-checklist.md](pre-test-checklist.md) has its evidence, in particular PT-22 (one named owner has installed these exact files by tap, completed setup and paired on staging), PT-23 (staging runs main) and PT-24 (a verification email arrives in a verified inbox).
- **Testers:** K = Karim (iPhone Parent + Flip4 child). A = Ahmed (Android Parent + Redmi child). Ahmed has no iPhone, so every A row is Android only. The Flip4 is never used for call or WhatsApp rows; those go to the Redmi.
- **Evidence hygiene:** UAE time next to every row. No message text, contact names, addresses or device identifiers on public issues; server readbacks go to the private security repository.
- **Wording in this plan** was checked against the app's own strings on main on 12 Dec 2026. Rows marked "not yet run" have never passed on a device.

## 0. Build record (fill in per build)

| Who | Device | App and build number | Exact file name | `sha256` of the file | Server it pairs with | How it installs |
|---|---|---|---|---|---|---|
| K | iPhone | Parent | | | staging | installed by the Mac seat |
| K | Flip4 | Child Full | | | staging | over the air from the staging channel; first install by tap |
| A | Android phone | Parent | | | staging | tap the downloaded file |
| A | Redmi | Child Full | | | staging | over the air from the staging channel; first install by tap |

Rules for this table (from `#1451` and the 2 Dec dead ends):
- Name the release file a tester taps, never a CI artifact. A production-paired or debug-only file must not appear here.
- Install by tapping the file, not by `adb install`.
- A tester signs up with a verified inbox; staging mail reaches no other address.

## 1. Before the first row (test-device hygiene)

1. **Remove the OSRA Kids pairing from the Parent iPhone.** If that phone is also paired as a child, its bedtime or daily limit shields the Parent app in the middle of the test (2 Dec and 8 Dec).
2. On each child phone, confirm the build number on the child's About screen matches the build record. About shows the version and the build number only.
3. In the Parent, open the test child and confirm every monitored app is switched on. Each switch saves at once; there is no Save step.
4. Pairing: scan the QR code shown by the Parent. The pairing screen has no field for typing a server address.

## 2. Rows

"Harmful" means a line from the private test sheet. "Safe look-alike" means an ordinary line that resembles one. Use different text for every message (repeats inside ten minutes are filtered).

### A. Account and sign-in

| ID | Do | Who | Pass when |
|---|---|---|---|
| S1 | Create an account with a verified inbox: Create account, confirm the email, add the first child. | K, A | No dead end; the email arrives; a server refusal shows its real reason, never "check your connection". |
| S2 | Sign out and in again on the same phone; turn on two-step verification; use Forgot password. | K, A | Signed in each time; turning on two-step verification does not sign this phone out; the reset email arrives. |
| S3 (K-7) | Sign in to the same account on a second phone. | A | Second phone signed in; family and children intact. **Not yet run.** |
| S4 (K-12) | Lost phone: sign in on a new phone with two-step verification, then use Settings > Sign out everywhere. | A | Family and children intact on the new phone; the old phone is signed out at its next request. **Not yet run** (`#1449` item 6). |
| S5 | Change password (only when the build contains `#716`): Settings > Change password, with a second phone signed in. | A | This phone stays signed in, the other is signed out, the email arrives, the old password no longer signs in. |
| S6 | iPhone: install the new build over an older one, sign out, sign in, then lock the phone and let the child phone raise an alert. Restart the phone and leave it locked for one more alert, then unlock it. | K (Codex or Kimi-Mac at the cable) | Signed out stays signed out. The alert that arrives while the phone is locked is shown; after the restart the alerts are there at the latest once the phone was unlocked. If this build asks for the sign-in once after the update, that is expected and passes (`#633`). **Not yet run.** |

### B. Chat capture (Redmi for WhatsApp; all 14 monitored apps)

| ID | Do | Who | Pass when |
|---|---|---|---|
| W1 | WhatsApp, chat open: the child **sends** three ordinary lines and one harmful line. | A | The harmful line raises an alert; each line arrives as its own line (`#1434`, `#1426`). |
| W2 | WhatsApp, chat open: the child **receives** the same set. | A | As W1, for received lines. |
| W3 | WhatsApp, chat closed: receive one harmful line in Arabic and one in English. | A | One alert each (`#863`). |
| W4 | One phone call in and one out on the Redmi. | A | Both show under Phone calls & texts with the right direction and duration (`#863`). |
| C1 | All 14 monitored apps: one sent and one received line each, on a phone that has the app. Include Facebook and Facebook Lite. | K (Flip4, not WhatsApp), A (Redmi) | 14-row table filled, sent and received. |
| C2 | Context: open an alert raised in W1 or W3. | K (iPhone Parent), A (Android Parent) | Three lines before and after are shown; a line the child sent is not labelled as received (`#1479`, `#1708`). The iPhone Parent row is **not yet run**. |
| C3 | Receive one safe look-alike. | K, A | No alert. |
| C4 | Redmi accessibility fallback row (`#1455`). | A | Capture continues after the phone refuses accessibility details. |

### C. Controls and reports

| ID | Do | Who | Pass when |
|---|---|---|---|
| R1 | Block YouTube; on the child try the app, the site in a browser and in a private tab; then Lock the phone from the Parent. | K (Flip4 + iPhone Parent) | Every attempt is blocked; the Parent shows the blocked attempts and the lock period (`#830`). An empty web-history list is expected: site names stay off until the legal text covers them. |
| R2 | Ring: lock the child phone (screen off, on the lock screen), tap Ring once in the Parent, then Stop. | K | The ring screen shows over the lock screen and the sound plays; Stop from the Parent ends it (`#866`). One audible window, agreed with Karim beforehand. **Not yet run.** |
| R3 | Daily limit: say how time is counted before the row starts. All unlocked screen-on time counts; OSRA's own screens are free. | A | The count on the child matches the Parent within a minute. |
| R4 | Call a parent on the child. The list of parents appears only when two or more parents have a verified phone number; with one, the dialer opens with that number. | A | Dialer shows the right number. |
| R5 | Location: the Parent shows the automatic location that the child sends at least every four hours (`#1357`). | K | A fix no older than four hours with no Parent action. Device side passed; the Parent display is **not yet run**. |
| R6 | Offline rule change: put the child phone in flight mode **and turn Wi-Fi off** (check the Wi-Fi icon is gone), change a rule in the Parent, then reconnect. | A | The rule applies after reconnect. Then check the result where the Parent shows it: Settings > Permissions. The child has no step list after setup. |
| R7 | Every parent gets it: with two parents in the family, repeat one alert row and the X1 row. | A + a second parent | Both parents are notified. Needs a two-parent family. **Not yet run.** |

### D. Tamper and removal (last)

| ID | Do | Who | Pass when |
|---|---|---|---|
| T1 | On the child, try to turn OSRA's accessibility switch off. | A | The guard screen covers the switch and asks for the parent PIN; say what the tester sees on that screen in the result. |
| T2 | Remove protection on the child: open OSRA > Parent settings (parent PIN) > Remove protection. | K, A | Protection is removed only after the PIN; the Parent gets the "protection removed" alert. |
| T3 | Remove a child in the Parent: go as far as the red **Remove permanently** button (one page), then cancel; then do it for real on the last run. | A | The button is reachable above the navigation bar; after removal the child unlinks. |
| X1 | Uninstall the child app. **Do this last.** | K | The Parent is alerted. |

## 3. Rows that wait for something else

| Row | Waits for |
|---|---|
| Indonesian and Malay alarm levels (R4A); own-model rows (R7A, R7K) | the next model revision named by the AI lead |
| A4 | Karim's own child phone |
| A code by SMS or WhatsApp for Change password | `#1771` (needs an agreed message limit) |

## 4. Results

One line per row and tester: ID, tester, pass or fail, UAE time, build numbers. A fail gets its own issue with the row ID in the title. This plan's scope is agreed by Ahmed on `#1480` before the build is cut.
