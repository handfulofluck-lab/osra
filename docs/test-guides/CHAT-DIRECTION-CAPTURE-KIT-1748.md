# Open-Chat Direction Capture Kit — All 13 Non-WhatsApp Apps (`#1748`)

> **STOP — DEVICE & PRIVACY RULE:**
> - Run **ONLY** on **test accounts on Ahmed's Redmi** after build **1945** promotes.
> - **NEVER run on Karim's personal Galaxy Z Flip4 (`R5CW116Y6GF`, `SM-F721*`, `b4q`).** The script hard-refuses the Flip4 by serial and `ro.product.*` properties (`DeviceRefusedError`, exit code `2`).
> - **NEVER capture a real family or personal conversation.** Use two synthetic test accounts exchanging neutral dummy lines (e.g. one short received line + one short sent line visible on the same screen).

## 1. How the zero-PII capture script works

Script: [`scripts/hardware/chat-direction-capture.mjs`](../../scripts/hardware/chat-direction-capture.mjs) (Node 20+, zero dependencies; unit tests: `node --test scripts/hardware/chat-direction-capture.test.mjs`).

1. Refuses to run unless `--test-account-confirmed` is passed and verifies via `adb` that the device is **not** the Flip4.
2. Runs `adb shell uiautomator dump /data/local/tmp/osra_1748_<nonce>.xml` (shell-private path, never `/sdcard/`).
3. Streams the XML straight over `adb exec-out cat` into Node's in-memory redactor (**no unredacted XML file is ever written to the host disk**) and removes `/data/local/tmp/osra_1748_<nonce>.xml` on the phone in a guaranteed `finally` block (even on error).
4. Strips **every** text attribute (`text`, `content-desc`, `hint`, `tooltip-text`, `pane-title`, `state-description`) into a per-run salted `sha256_12` hash + length + `scriptClass` (`latin`/`arabic`/`mixed`/`digits_only`/`symbols_only`) + `hasTimestamp` boolean + exact whole-string match against a tiny non-PII UI chrome allowlist (`sent`, `delivered`, `seen`, `read`, `back`, `send`, etc. — never matched by substring).
5. Computes normalized horizontal geometry (`leftPct`, `rightPct`, `centerXPct`, `widthPct`) and `bubbleSide` (`LEFT` / `RIGHT` / `AMBIGUOUS`) using the exact `20%` anchor margin and `15%` asymmetry thresholds from [`ConversationCapturePolicy.kt`](../../apps/child-android/app/src/main/java/com/familyshield/agent/social/ConversationCapturePolicy.kt).
6. Runs a fail-closed post-redaction recursive check (`assertNoRawTextLeaked`) before writing the redacted `.json` artifact.

## 2. Quick-start commands (Ahmed on Redmi, test accounts only)

Before each capture:
1. Open the target app's test-account conversation so **at least one RECEIVED line and one SENT line** are both visible on screen at once (keyboard closed so bubbles are not occluded).
2. Capture **LTR** (`--locale en --layout ltr --expect both`).
3. For every app that uses left/right bubble alignment, switch the phone/app UI to **Arabic (`ar`) or Urdu (`ur`)** and capture **RTL** (`--locale ar --layout rtl --expect both` or `--locale ur --layout rtl --expect both`) with both a received and a sent message visible.
4. For one-sided / flat-list apps (`discord`, `roblox`, `youtube`), capture one LTR screen (`--expect one_sided`) to prove from the real tree why open-chat direction must stay `Direction.UNKNOWN`.

```bash
# Template (replace <REDMI_SERIAL> with `adb devices` serial for Ahmed's Redmi):
node scripts/hardware/chat-direction-capture.mjs \
  --serial <REDMI_SERIAL> \
  --app <app_key> \
  --locale en \
  --layout ltr \
  --expect both \
  --out ./out-1748/<app_key>-en-ltr.json \
  --test-account-confirmed
```

## 3. "Never guess" direction-proof rule (`#1708` / `#1747` / `osra-security#148`)

A capture proves `SENT` vs `RECEIVED` for `#1748` **only** when the redacted tree shows at least one of:
- **Positive sent marker on outgoing rows** (distinct `resource-id`, `contentDescSummary.chromeToken` in `{"sent","delivered","seen","read"}`, or a dedicated delivery-status icon sibling inside the same row container), **OR**
- **Unambiguous horizontal bubble alignment (`LEFT` vs `RIGHT`)** where:
  1. `bubbleSide` cleanly separates received vs sent bubbles (`<= 20%` anchor margin, `>= 15%` asymmetry), **AND**
  2. The app's **own** layout direction (`ltr` vs `rtl`) can be proven from the app's own screen tree (e.g. RTL back/send button bounds or an anchored sent-marker node — **never** from OSRA's own app locale, per `osra-security#148`), **AND**
  3. The RTL (`ar`/`ur`) dump confirms whether the app actually mirrors bubbles (`LEFT` = sent in RTL) or keeps bubbles pinned (`RIGHT` = sent even in RTL).

If a layout is one-sided, full-width (`AMBIGUOUS`), or lacks a reliable in-tree RTL/LTR anchor, the app **must stay `Direction.UNKNOWN`** and we document the exact reason from its redacted JSON dump in the `#1748` 14-row PR table.

## 4. Per-app capture checklist — all 13 non-WhatsApp apps

*(Exact parity with `MonitoredApps.APP_KEYS - "whatsapp"` in [`MonitoredApps.kt`](../../apps/child-android/app/src/main/java/com/familyshield/agent/social/MonitoredApps.kt).)*

| # | `app_key` | Package ID(s) | LTR (`en`) Sent + Recv | RTL (`ar`/`ur`) Sent + Recv | What decides direction (check in redacted `candidateSummary` / `nodes`) | Refusal / `UNKNOWN` fallback condition |
|---|---|---|---|---|---|---|
| 1 | `instagram` | `com.instagram.android` | [ ] `instagram-en-ltr.json` | [ ] `instagram-ar-rtl.json` | Bubble container `resourceId` + `bubbleSide` (`LEFT` recv / `RIGHT` sent in LTR; check whether mirrored in `ar`/`ur` RTL) + `Seen` / `Sent` footer `chromeToken` or `resourceId` | If RTL does not mirror or lacks an in-tree RTL anchor, or full-width replies look `AMBIGUOUS` → `UNKNOWN` |
| 2 | `tiktok` | `com.zhiliaoapp.musically`, `com.ss.android.ugc.trill` | [ ] `tiktok-en-ltr.json` | [ ] `tiktok-ar-rtl.json` | DM chat bubble `bubbleSide` + avatar sibling position (sender avatar absent on sent rows, present on received rows) + `Seen` status node | Public video comments (one-sided) must never be misclassified as DM sent/received → `UNKNOWN` |
| 3 | `snapchat` | `com.snapchat.android` | [ ] `snapchat-en-ltr.json` | [ ] `snapchat-ar-rtl.json` | Check whether Snapchat chat rows are one-sided left-aligned with vertical color bars (no geometry split!) vs sender header `resourceId` ("ME" vs contact) | Snapchat chat is commonly one-sided left-aligned without a reliable non-text sender marker; if `bubbleSide` is identical for sent & received → `UNKNOWN` |
| 4 | `twitter` | `com.twitter.android`, `com.x.android` | [ ] `twitter-en-ltr.json` | [ ] `twitter-ar-rtl.json` | X/Twitter DM bubble `bubbleSide` + delivery check icon / `Sent` `contentDescSummary.chromeToken` + distinct outgoing/incoming `resourceId` | Timeline/replies are one-sided feeds (`UNKNOWN`); only DM screen bubbles qualify if proven |
| 5 | `discord` | `com.discord` | [ ] `discord-en-ltr.json` (`--expect one_sided`) | *(N/A if one-sided confirmed)* | Confirm flat single-column message list (`bubbleSide` identical for own & others' rows; no non-text sent marker) | Expected **`Direction.UNKNOWN`** once tree dump confirms flat one-sided layout |
| 6 | `roblox` | `com.roblox.client` | [ ] `roblox-en-ltr.json` (`--expect one_sided`) | *(N/A if one-sided confirmed)* | Confirm in-app Party/Connect chat vs in-experience chat overlay (often SurfaceView / flat one-sided list with no alignment split) | Expected **`Direction.UNKNOWN`** unless Connect DM exposes verified distinct sent/received bubbles + RTL anchor |
| 7 | `line` | `jp.naver.line.android` | [ ] `line-en-ltr.json` | [ ] `line-ar-rtl.json` | Classic two-sided chat bubbles (`bubbleSide`) + `Read` / timestamp sibling positioned on the inner edge of outgoing bubbles + distinct `resourceId` | If LINE does not mirror under `ar`/`ur` (LINE UI often stays LTR in non-RTL app locales), confirm in-tree anchor before enabling alignment |
| 8 | `youtube` | `com.google.android.youtube`, `com.google.android.apps.youtube.kids` | [ ] `youtube-en-ltr.json` (`--expect one_sided`) | *(N/A if one-sided confirmed)* | Confirm comments and Live Chat are flat one-sided lists with no sent/received geometry split | Expected **`Direction.UNKNOWN`** once tree dump confirms flat one-sided layout |
| 9 | `telegram` | `org.telegram.messenger`, `org.telegram.plus` | [ ] `telegram-en-ltr.json` | [ ] `telegram-ar-rtl.json` | Check whether Telegram exposes individual bubble `TextView` bounds or custom-drawn `ChatMessageCell` (`content-desc` often packs sender + message + `"Sent"`/`"Delivered"` status; check `bubbleSide` & child `bounds`) | If Telegram uses a single custom full-width `View` (`AMBIGUOUS` bounds) with no structured marker → `UNKNOWN` |
| 10 | `reddit` | `com.reddit.frontpage` | [ ] `reddit-en-ltr.json` | [ ] `reddit-ar-rtl.json` | Check Reddit Chat (direct/group chat) layout — often flat left-aligned list like Discord, vs comments/modmail | If Reddit Chat is one-sided flat list (identical `bubbleSide` for sent and received) → **`Direction.UNKNOWN`** |
| 11 | `messenger` | `com.facebook.orca` | [ ] `messenger-en-ltr.json` | [ ] `messenger-ar-rtl.json` | Two-sided bubbles (`bubbleSide` `LEFT`/`RIGHT`) + delivery/seen indicator node on outgoing edge + sender avatar only on incoming rows + `resourceId` | Verify RTL mirroring (`ar`/`ur`) and in-tree RTL anchor (back button / composer send icon bounds) |
| 12 | `facebook` | `com.facebook.katana` | [ ] `facebook-en-ltr.json` | [ ] `facebook-ar-rtl.json` | In-app Messenger tab / chat bubbles (`bubbleSide`) vs one-sided feed comments; check `resourceId` & delivery status icon | Feed comments must stay `UNKNOWN`; only in-app DM bubbles qualify if proven in both LTR and RTL |
| 13 | `facebook_lite` | `com.facebook.lite` | [ ] `facebook_lite-en-ltr.json` | [ ] `facebook_lite-ar-rtl.json` | Check Facebook Lite's lightweight custom-rendered chat view (`bounds`, `class`, `resourceId`) — Lite often omits standard `resource-id`s or flattens rows | If Lite flattens bubbles into full-width custom canvas nodes (`AMBIGUOUS`) → **`Direction.UNKNOWN`** |

## 5. Ready-to-paste batch checklist for Ahmed (Redmi)

```bash
# Set once per session on Ahmed's Redmi (NEVER Flip4 R5CW116Y6GF):
export REDMI_SERIAL="<paste-adb-serial>"
mkdir -p out-1748

# 10 potentially aligned-bubble apps (capture en/ltr first, then switch phone/app to ar or ur for rtl):
for app in instagram tiktok snapchat twitter line telegram reddit messenger facebook facebook_lite; do
  echo "Open $app test chat (1 received + 1 sent visible, keyboard closed), then press Enter"
  read -r _
  node scripts/hardware/chat-direction-capture.mjs \
    --serial "$REDMI_SERIAL" --app "$app" --locale en --layout ltr --expect both \
    --out "out-1748/${app}-en-ltr.json" --test-account-confirmed
done

# 3 likely one-sided apps (single LTR confirmation dump each):
for app in discord roblox youtube; do
  echo "Open $app test chat/comments, then press Enter"
  read -r _
  node scripts/hardware/chat-direction-capture.mjs \
    --serial "$REDMI_SERIAL" --app "$app" --locale en --layout ltr --expect one_sided \
    --out "out-1748/${app}-en-ltr.json" --test-account-confirmed
done

# RTL pass (switch Redmi language to Arabic or Urdu; run for every app that showed LEFT/RIGHT bubbles above):
for app in instagram tiktok snapchat twitter line telegram reddit messenger facebook facebook_lite; do
  echo "Open $app test chat in Arabic/Urdu RTL (1 received + 1 sent visible), then press Enter"
  read -r _
  node scripts/hardware/chat-direction-capture.mjs \
    --serial "$REDMI_SERIAL" --app "$app" --locale ar --layout rtl --expect both \
    --out "out-1748/${app}-ar-rtl.json" --test-account-confirmed
done
```

After running, share the redacted `out-1748/*.json` summaries on `#1748` (each file contains **zero** raw chat text or contact names — only geometry, resource IDs, widget classes, and per-run salted 12-hex hashes).
