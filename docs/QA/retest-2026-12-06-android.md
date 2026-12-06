# Android retest checklist — combined build, 6 Dec 2026

Android only. Ahmed's run: 22:00–23:00 UAE. No iPhone, no Mac, no production — staging
(`https://api.staging.osratech.com`) and the two signed staging assets only.

## 0. Record the build you actually ran

| Field | How to get it | Value |
| --- | --- | --- |
| Parent `versionName` / `versionCode` | Settings › About in the app |  |
| Parent APK `sha256` | hash the private Parent asset you installed |  |
| Previous Parent build installed over | e.g. 1511, older, or "uninstalled 1855" |  |
| Child Full `versionCode` | in-app version screen, or `adb shell dumpsys package com.osratech.child.full \| grep versionCode` |  |
| APK `sha256` | hash the file you installed |  |
| Device model + Android version | Settings › About phone |  |
| Date and start time |  |  |

**Stop here if the two versionCodes are not the ones Claude named.** A receipt that cannot
say which binary it ran is not a receipt.

> **The Parent build number and the Child `versionCode` can read the same** (e.g. Parent 1601 / Child
> 1601) while being unrelated binaries with different signers. Hash each one separately; a number match
> proves nothing. The Parent asset installs over lab Parent 1511 or older — a phone carrying a CI debug
> Parent must uninstall it first, or the build under test is not the one you think.

**Build kind decides whether the gate rows count at all** (`docs/QA/TESTING-STRATEGY.md` §3b,
issue #178). Since #170 every debug APK declares `android:testOnly="true"` and is `debuggable`, and
its device admin is a test admin. Such a build cannot open the Phase 1 tamper gate, and every row it
produces is recorded `NOT EVIDENCE (testOnly/debuggable build)`.

- The Child must be the **release-signed staging 1601**: `sha256`
  `5120d4543f2e13373f9c193547478dd088ad0fed1d429999eb3808ab2f607c7f`, 25,514,452 bytes.
- If a debug Child APK is installed instead, still run the run — but prefix every row in sections
  **D** and **E** with `NOT EVIDENCE`, because a PASS there says nothing about the shipped artefact.

## A. #1517 — a flagged-search alert must show the search words

Today the words live only in Search & web safety › vault; the alert card itself is the fix.

- [ ] Child: run a search that raises a concern (use the #1517 fixture wording, not a new phrase).
- [ ] Parent: open that alert's **in-app detail**. The search phrase appears there, verbatim.
      The words belong in the opened detail — **not** on the lock screen.
- [ ] Parent: the **lock-screen / push text stays text-free** (no search phrase in the notification).
      A phrase on the lock screen is a fail, not a bonus.
- [ ] **Child:** run a **second** flagged search inside the same five-minute window as the first.
      It must appear in that same alert's detail, not open a separate unexplained row.
- [ ] Arabic: repeat once with the parent app in Arabic. Check the phrase renders right-to-left
      inside the sentence and is not truncated at 320 px / 200% text.
- [ ] Long phrase (the fixture's longest) does not push the card's buttons off-screen.

## B. Build-1881 finding → #1571 — Remove device must ask for re-auth

Ahmed's finding: on an older Parent build, tapping **Remove device** showed no password sheet and
the app said "connection error".

- [ ] Tap **Remove device**. Expect the password / re-auth sheet. Parent 1601 carries it, so a
      missing sheet is a **fail** — not a build mismatch.
- [ ] Cancel at the sheet: the device is still listed afterwards.
- [ ] If an error still appears, record the exact string. The misleading "connection error" copy is
      what #1571 fixes; **that copy alone** is the known-open exception.

> Known-open here means only the wording. The sheet itself is required acceptance on this build.

## C. #1551 — WhatsApp with the chat open (the P0)

Root cause was the parser reading the pre-bubble tree; measured on the Flip4, WhatsApp 2.26.47.82.
Fix is in `ConversationCapturePolicy`.

- [ ] Open a WhatsApp chat. **Receive** one line. Then **send** one line.
- [ ] **Capture row:** two `/v1/social/scan` rows exist for those two lines (evidence: row ids).
- [ ] **Scoring row:** both are scored. Record the score and the category for each — capture without
      a score is a half pass, and scoring without capture is impossible.
- [ ] **Alert row:** per the parent's notification level, an alert appears.
- [ ] **Harmless control:** send a harmless line, then produce a **matched receipt** for it. The
      receipt comes from **staging, not the phone**: release builds log nothing about social capture,
      upload or scores, so a tester holding only the handset cannot produce it. It has to be pulled by
      whoever holds staging access — ids, times, app key, direction, score, category, model id and
      fallback flag, with no text and no sender values. Plan the run around that dependency.
      captured **and** scored by the **named model, with no fallback**. Only then does "no alert"
      mean anything — an unscored line produces no alert for the wrong reason. If capture or scoring
      is missing, mark the control **unverified**, not passed. An alert on the control is a false
      positive and a fail.
- [ ] Control: close the chat, send one line. It must still be captured (this row already worked).
- [ ] Boundary: a line in a **non**-WhatsApp app that only *looks* like a chat row must not be read as
      WhatsApp (the #958 / osra-security#116 boundary).
- [ ] Spot-check two other keys from the table below: one of `telegram`, `instagram`, `snapchat`.

### The 14 monitored keys (`social/MonitoredApps.kt`)

Only WhatsApp matches by view-id (`conversation_row_text`, `conversation_row_text` on `w4b`). The other
13 read every visible text node and select candidates by text, so a hidden layout wrapper cannot remove
their input — which is exactly why the WhatsApp defect stayed hidden while the suite was green.

Record a result per key: **captured / scored / alerted / not-run**. Every one of the fourteen gets a
row, and an untested key is written `not-run` rather than left blank — a blank reads as passed.

| # | key | packages | result |
| --- | --- | --- | --- |
| 1 | `whatsapp` | `com.whatsapp`, `com.whatsapp.w4b` (two rows, one key) |  |
| 2 | `instagram` | `com.instagram.android` |  |
| 3 | `tiktok` | `com.zhiliaoapp.musically`, `com.ss.android.ugc.trill` |  |
| 4 | `snapchat` | `com.snapchat.android` |  |
| 5 | `twitter` | `com.twitter.android`, `com.x.android` |  |
| 6 | `discord` | `com.discord` |  |
| 7 | `roblox` | `com.roblox.client` |  |
| 8 | `line` | `jp.naver.line.android` |  |
| 9 | `youtube` | `com.google.android.youtube`, `com.google.android.apps.youtube.kids` |  |
| 10 | `telegram` | `org.telegram.messenger`, `org.telegram.plus` |  |
| 11 | `reddit` | `com.reddit.frontpage` |  |
| 12 | `messenger` | `com.facebook.orca` |  |
| 13 | `facebook` | `com.facebook.katana` (#1358) |  |
| 14 | `facebook_lite` | `com.facebook.lite` (#1470, its own parent row) |  |

`sms` is a separate internal context scope, not a fifteenth monitored app.

## D. #1533 — uninstall started from the home screen

Run on **both** the Redmi and the Flip4 if both are to hand; otherwise say which you used.

- [ ] Long-press the OSRA icon → **Uninstall** → expect the PIN gate and a parent alert.
- [ ] **Negative case, equally important:** long-press → **Remove** (takes the shortcut off the home
      screen only). This must **not** PIN-gate and must **not** alert. This is what #1533 changed.
      If the launcher in hand has no *Remove* item because shortcut removal is drag-to-trash, record
      this row **`not-run`** with the launcher named — do not mark it failed, and do not skip it
      silently. The Redmi and the Flip4 do not necessarily present the same menu.
- [ ] After both, device admin is still active and protection is still on.
- [ ] Arabic launcher (MIUI Arabic): repeat the negative case once — «إزالة» alone must not gate.

## E. #1512 — notification levels

Levels are per parent, per category: `alert`, `quiet`, `app_only`. `sos` and `tamper` are locked to
`alert` and the API refuses a write that lowers them. **No level ever removes an alert from the
Alerts tab.**

- [ ] Pick one non-locked category. Set **alert**: notification with sound and banner.
- [ ] Set **quiet**: no sound, no banner — and the alert is still in the Alerts tab.
- [ ] Set **app_only**: no system notification at all — alert still in the Alerts tab.
- [ ] Try to lower **sos**: the control is disabled or the write is refused.
- [ ] Try to lower **tamper**: same.
- [ ] Force a tamper (disable accessibility or similar) and confirm it still wakes with sound
      regardless of the category's level.
- [ ] Change level on parent A's phone; parent B's phone keeps its own level (per-parent, not per-family).

### E2. #1512 catch-up — required acceptance, was a gap, fixed in this build

An alert created while its category was **app_only** must, after the category is re-enabled:

- [ ] stay visible in the app, **and**
- [ ] **no new system notification** is generated for that old alert — a replay of the original
      defect must not pass this row, so "it notified" is not the observation here, "it did not" is, **and**
- [ ] a **new** eligible alert must then be able to notify.

All three must be checked on the handset. **Mark this untested until you have the result** — the merge
receipt records the catch-up and the SOS/tamper regressions passing in tests, which is not a handset
result.

## F. Known-open, do not fail the build for these

- Home-screen uninstall detection in launcher languages other than English and Arabic (K31-Mac's
  follow-up). Device admin still refuses the uninstall; only the PIN gate and alert are missing.

## G. Evidence per row

Evidence is **synthetic rows only**, with private details redacted — no real family data in a
screenshot or a log line. Screenshot for every parent-side row. For child-side rows add one `adb logcat` line or the
`/v1/social/scan` row id. Mark each row **pass / fail / not-run**, and write the exact text you saw
when a row fails — a paraphrase cannot be acted on.
