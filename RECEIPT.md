# Android Lock screen v2 (#1302) — UI/UX & Arabic Bureau visual review frames

- **Source commit:** `cf2e495aae5602ebb150b90a1e3ff69d717eee68` (`origin/main` after PR #1302 merged)
- **Production composable under test:** `com.familyshield.agent.commands.OverlayScreen` in `apps/child-android/app/src/main/java/com/familyshield/agent/commands/LockActivity.kt` (rendered inside production `MaterialTheme` + `Surface(Modifier.fillMaxSize(), color = Color(0xFF131318))`)
- **Capture harness:** Uncommitted debug-only `LockFrameCaptureActivity` (`fullDebug`, `testOnly`, never committed to any product branch) passing `Locale("en")` / `Locale("ar")` + `LocalLayoutDirection` (`Ltr` / `Rtl`), `mode = LockMode.LOCKED`, and either `0` always-allowed apps or `3` sample allowed apps (2 real emulator launcher icons: `Phone` + `Clock`, plus 1 initial-fallback tile: `Study` / `الدراسة`).
- **Device & environment:** Local Android 14 (API 34) x86_64 emulator (`osra-test`, `emulator-5554`, `swiftshader_indirect`). Zero physical phone access (`R5CW116Y6GF` untouched), zero pairing, zero network calls, zero real family data.
- **Display configurations (`320 dpi` = `2x` density):**
  - `390x844 dp @ 100%` font scale -> `780x1688 px`, `wm density 320`, `font_scale 1.0`
  - `320x568 dp @ 200%` font scale -> `640x1136 px`, `wm density 320`, `font_scale 2.0`

## Frame index (8 PNGs)

| File | Locale / Dir | State | Viewport (`dp`) | Font scale | Pixels (`2x`) | Visual inspection notes |
|---|---|---|---|---|---|---|
| `lock_en_with_apps_390.png` | EN (LTR) | Locked + 3 allowed apps | `390x844` | `100%` | `780x1688` | Crisp, centered, all 3 tiles + both buttons + footer above fold |
| `lock_en_no_apps_390.png` | EN (LTR) | Locked, no allowed apps | `390x844` | `100%` | `780x1688` | Crisp, centered, both buttons + footer above fold |
| `lock_ar_with_apps_390.png` | AR (RTL) | Locked + 3 allowed apps | `390x844` | `100%` | `780x1688` | Crisp RTL tile order (`Phone` right -> `Clock` center -> `الدراسة` left), all controls above fold |
| `lock_ar_no_apps_390.png` | AR (RTL) | Locked, no allowed apps | `390x844` | `100%` | `780x1688` | Crisp RTL copy, both buttons + footer above fold |
| `lock_en_with_apps_320_200.png` | EN (LTR) | Locked + 3 allowed apps | `320x568` | `200%` | `640x1136` | **F1 + F2 below:** 3rd tile (`Study`) horizontally squeezed (`"St"`); Emergency/Call buttons pushed below fold (scrollable) |
| `lock_en_no_apps_320_200.png` | EN (LTR) | Locked, no allowed apps | `320x568` | `200%` | `640x1136` | Headline + body + both buttons fit cleanly; footer note sits just below fold (scrollable) |
| `lock_ar_with_apps_320_200.png` | AR (RTL) | Locked + 3 allowed apps | `320x568` | `200%` | `640x1136` | **F1 + F2 below:** 3rd tile (`الدراسة`, far-left in RTL) squeezed to ~48 dp (`"الدر\nا..."`); buttons pushed below fold (scrollable) |
| `lock_ar_no_apps_320_200.png` | AR (RTL) | Locked, no allowed apps | `320x568` | `200%` | `640x1136` | Crisp RTL copy, both buttons + footer note visible above fold |

## Real layout findings observed at `320x568 @ 200%` (honest capture of merged `#1302`)

1. **F1 — 3rd allowed-app tile squeezed on `320 dp` width (`LockActivity.kt`):**
   - Root `Column` applies `padding(32.dp)` (`64 dp` horizontal total -> `256 dp` inner width on a `320 dp` screen).
   - `alwaysAllowedApps.chunked(3)` places 3 `AllowedAppIconTile`s each with `Modifier.width(92.dp)` and `horizontalArrangement = Arrangement.spacedBy(12.dp)` -> `3 * 92 + 2 * 12 = 300 dp > 256 dp`.
   - The first two tiles take `92 dp` each and the third tile is compressed to ~`48 dp`, clipping `"Study"` -> `"St"` (EN) and `"الدراسة"` -> `"الدر\nا..."` (AR RTL).
2. **F2 — Emergency / Call buttons pushed below fold at `320x568 @ 200%` when allowed apps are present:**
   - The root `Column` is vertically scrollable (`verticalScroll(rememberScrollState())`), so the buttons remain reachable by scrolling, and on `390x844 @ 100%` everything sits comfortably above the fold. However, at `320x568 @ 200%` with allowed apps shown, the headline + subtitle + `"Always allowed"` tiles fill the first viewport and push `"Emergency call"` / `"Call a parent"` below the initial fold.
