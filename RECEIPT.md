# Android C-05 Family Agreement — Calls & texts done state (#1340, re-render at `bcdfda63`)

- **Source commit:** `bcdfda63b5354feee0107780d442ec15ed9e4d23` (`origin/k31/1287-followups`, Codex's `fix(android): keep agreement progress visible at large text`)
- **Production composable under test:** `com.familyshield.agent.ui.pairing.OnboardingFamilyAgreementScreen` in `apps/child-android/app/src/main/java/com/familyshield/agent/ui/pairing/OnboardingWelcomeAndStepsScreen.kt`, wrapped in production `OsraTheme.OsraTheme(darkTheme = isDark)`.
- **Capture harness:** Uncommitted debug-only `CallSmsDoneFrameCaptureActivity` (`fullDebug`, `testOnly`, never committed to any product branch) rendering the **resting, unscrolled** state with production `strings.xml`, `optionalCallSmsDone = localized.getString(R.string.setup_call_sms_done)`, `progressLine = localized.getString(R.string.onboarding_progress_complete)`, `optionalCallSmsPrompt = null`, `optionalCallSmsButton = null`, `rulesCard = null`, `onGrantCallSms = null`.
- **Device & environment:** Local Android 14 (API 34) x86_64 emulator (`antigravity-ar`, `emulator-5556`, `swiftshader_indirect`). Physical phone (`R5CW116Y6GF`) and Kimi Code's `emulator-5554` untouched; zero pairing, zero network calls, zero real family data.
- **Display configurations (`320 dpi` = `2x` density):**
  - `320x568 dp @ 200%` font scale -> `640x1136 px`, `wm density 320`, `font_scale 2.0`
  - `390x844 dp @ 100%` font scale -> `780x1688 px`, `wm density 320`, `font_scale 1.0`

## Frame index (8 unscrolled PNGs)

| File | Locale / Dir | Theme | Viewport (`dp`) | Font scale | Pixels (`2x`) | Honest visual inspection |
|---|---|---|---|---|---|---|
| `c05_ar_light_320_200.png` | AR (RTL) | Light | `320x568` | `200%` | `640x1136` | Green progress line (`اكتمل كل شيء. هاتفك محمي الآن.`), done line (`✓ المكالمات والرسائل القصيرة: مفعّلة`), and CTA (`تم، لنبدأ`) are **100% unclipped**. Note: 2nd line of grey subtitle (`البدء باستخدام هاتفك.`) is scrolled below the scroll-column edge |
| `c05_ar_dark_320_200.png` | AR (RTL) | Dark | `320x568` | `200%` | `640x1136` | Same as light AR `320x568 @ 200%` — progress line, done line, and CTA 100% unclipped; 2nd line of grey subtitle below scroll edge |
| `c05_en_light_320_200.png` | EN (LTR) | Light | `320x568` | `200%` | `640x1136` | **Honest finding:** pinning `progressLine` below the scroll column shrinks the scroll area so the bottom of `"phone."` in the grey subtitle (`"Read these together before opening your phone."`) is clipped at the scroll edge right above `"All done. Your phone is protected."` |
| `c05_en_dark_320_200.png` | EN (LTR) | Dark | `320x568` | `200%` | `640x1136` | Same as light EN `320x568 @ 200%` — `"phone."` bottom clipped at scroll edge right above `"All done."` |
| `c05_en_light_390.png` | EN (LTR) | Light | `390x844` | `100%` | `780x1688` | Crisp, zero clipping |
| `c05_en_dark_390.png` | EN (LTR) | Dark | `390x844` | `100%` | `780x1688` | Crisp, zero clipping |
| `c05_ar_light_390.png` | AR (RTL) | Light | `390x844` | `100%` | `780x1688` | Crisp RTL, zero clipping |
| `c05_ar_dark_390.png` | AR (RTL) | Dark | `390x844` | `100%` | `780x1688` | Crisp dark RTL, zero clipping |
