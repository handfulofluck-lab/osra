# Android C-05 Family Agreement — Calls & texts done state (#1340) — UI/UX & Arabic Bureau visual review frames

- **Source commit:** `e132b3588d44e40f2d5ddbaac297aa58efa44717` (`origin/k31/1287-followups`, PR #1340 final strict-main head)
- **Production composable under test:** `com.familyshield.agent.ui.pairing.OnboardingFamilyAgreementScreen` in `apps/child-android/app/src/main/java/com/familyshield/agent/ui/pairing/OnboardingWelcomeAndStepsScreen.kt`, wrapped in production `OsraTheme.OsraTheme(darkTheme = isDark)` (`apps/child-android/app/src/main/java/com/familyshield/agent/ui/theme/OsraTheme.kt`).
- **Capture harness:** Uncommitted debug-only `CallSmsDoneFrameCaptureActivity` (`fullDebug`, `testOnly`, never committed to any product branch) passing `Locale("en")` / `Locale("ar")` + `LocalLayoutDirection` (`Ltr` / `Rtl`), `dark = false|true`, `optionalCallSmsDone = localized.getString(R.string.setup_call_sms_done)`, `optionalCallSmsPrompt = null`, `optionalCallSmsButton = null`, `progressLine = localized.getString(R.string.onboarding_progress_complete)`, `captureNotice = OnboardingPolicy.captureNoticeRes(BuildConfig.CAPTURE_NOTIFICATIONS, BuildConfig.CAPTURE_CALL_SMS)?.let { localized.getString(it) }`, `rulesCard = null`, `onGrantCallSms = null`.
- **Device & environment:** Local Android 14 (API 34) x86_64 emulator (`osra-test`, `emulator-5554`, `swiftshader_indirect`). Physical phone (`R5CW116Y6GF`) untouched; zero pairing, zero network calls, zero real family data.
- **Scope note:** Calls/texts done state only (`setup_call_sms_done`). MIUI `miui_popup_off` warning stays deferred to the Redmi row per Claude's 04:05 UAE plan (`7264929460`).
- **Display configurations (`320 dpi` = `2x` density):**
  - `390x844 dp @ 100%` font scale -> `780x1688 px`, `wm density 320`, `font_scale 1.0`
  - `320x568 dp @ 200%` font scale -> `640x1136 px`, `wm density 320`, `font_scale 2.0`

## Frame index (8 PNGs)

| File | Locale / Dir | Theme | Viewport (`dp`) | Font scale | Pixels (`2x`) | Visual inspection notes |
|---|---|---|---|---|---|---|
| `c05_en_light_390.png` | EN (LTR) | Light | `390x844` | `100%` | `780x1688` | Crisp; `✓ Calls and texts: on` cleanly aligned above `Done, let's start` |
| `c05_en_dark_390.png` | EN (LTR) | Dark | `390x844` | `100%` | `780x1688` | Crisp dark `OsraTheme` contrast; `✓ Calls and texts: on` clean above CTA |
| `c05_ar_light_390.png` | AR (RTL) | Light | `390x844` | `100%` | `780x1688` | Crisp RTL; `✓ المكالمات والرسائل القصيرة: مفعّلة` right-aligned with checkmark at RTL start edge |
| `c05_ar_dark_390.png` | AR (RTL) | Dark | `390x844` | `100%` | `780x1688` | Crisp dark RTL contrast; zero clipping or overlap |
| `c05_en_light_320_200.png` | EN (LTR) | Light | `320x568` | `200%` | `640x1136` | Crisp; all text + `✓ Calls and texts: on` + CTA fit cleanly with zero clipping |
| `c05_en_dark_320_200.png` | EN (LTR) | Dark | `320x568` | `200%` | `640x1136` | Crisp dark mode; all text + done line + CTA fit cleanly |
| `c05_ar_light_320_200.png` | AR (RTL) | Light | `320x568` | `200%` | `640x1136` | Done line wraps cleanly on 2 lines (unclipped, RTL); see scroll-boundary note below |
| `c05_ar_dark_320_200.png` | AR (RTL) | Dark | `320x568` | `200%` | `640x1136` | Same as light `320x568 @ 200%` AR; done line + CTA crisp and unclipped |

## Visual inspection note on `e132b358`

- **Placement & `320x568 @ 200%` AR scroll edge:** In `OnboardingWelcomeAndStepsScreen.kt:1556-1565`, `copy.optionalCallSmsDone` sits just outside the `Column(Modifier.weight(1f).verticalScroll(scroll))`, pinned directly above the `Done, let's start` / `تم، لنبدأ` CTA. At `390x844 @ 100%` (EN & AR, light & dark) and `320x568 @ 200%` (EN light & dark), everything fits above the fold with zero clipping. At `320x568 @ 200%` AR (light & dark), `✓ المكالمات والرسائل القصيرة: مفعّلة` wraps cleanly onto 2 unclipped lines and the CTA stays fully visible, while the last word `الآن.` of the upper scrollable progress line sits at the bottom edge of the scroll viewport (reachable by scrolling the upper column).
