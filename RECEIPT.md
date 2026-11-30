# PR #1340 (`k31/1287-followups`) — C-05 Large-Text (`200%`) Visual Verification Receipt

- **PR head commit:** `736df7f9e25a7fc554f14fb4f4ee1c662488987f` (fix (b) `34f6e60a` + clean fold onto `origin/main` `c8d8e85e`)
- **Captured by:** Neon (`c:\KARIM\osra neon`)
- **Capture time:** `2026-11-30 ~11:25 UAE` (`07:25 UTC`)
- **Emulator / build:** Isolated local AVD `antigravity-ar` (Android API 34, `-port 5556`, `emulator-5556`) running an uncommitted local `fullDebug` capture harness against exact PR head `736df7f9e25a7fc554f14fb4f4ee1c662488987f`. Physical Flip4 (`R5CW116Y6GF`) and `emulator-5554` (`osra-test`) were not touched.
- **Viewport & scaling:** `wm size 640x1136`, `wm density 320` (`320×568 dp` at `2x` retina), `settings put system font_scale 2.0`.
- **Note on `390×844 @ 100%`:** Untouched by fix (b) (`agreementUsesSingleScroll(fontScale)` is `false` below `1.5f`), so prior `390` frames on `store/uiux-1340-bcdfda63` carry unchanged per UI/UX Bureau's ruling (`#1340#issuecomment-7270391909`).

## Delivered Frames (6/6 required `320×568 @ 200%` PNGs)

| File | Locale / Mode / State | Visual Inspection Result |
|---|---|---|
| `c05_en_light_320_200_unscrolled.png` | EN · Light · Unscrolled | **Clean — zero text clipping.** Headline, full subtitle (`Read these together before opening your phone.`), full `All done. Your phone is protected.`, and full `✓ Calls and texts: on` all render unclipped; top edge of the `Done, let's start` button peeks cleanly at the bottom to show scrollability. |
| `c05_en_light_320_200_scrolled_finish.png` | EN · Light · Scrolled to Finish | **Clean.** Full `✓ Calls and texts: on` and full `Done, let's start` primary CTA sit cleanly inside the viewport above the system navigation bar. |
| `c05_en_dark_320_200_unscrolled.png` | EN · Dark · Unscrolled | **Clean — zero text clipping.** Matches EN light geometry and contrast in dark theme; top of `Done, let's start` CTA peeks cleanly at the bottom. |
| `c05_ar_light_320_200_unscrolled.png` | AR (RTL) · Light · Unscrolled | **Clean — zero text clipping.** `أسرة · OSRA`, `الخطوة 3 من 3`, `قواعد عائلتك`, full subtitle (`اقرؤوا هذه القواعد معًا قبل البدء باستخدام هاتفك.`), full `اكتمل كل شيء. هاتفك محمي الآن.` (no clip on `الآن.`), and full `✓ المكالمات والرسائل القصيرة: مفعّلة` all render cleanly; top edge of CTA peeks at the bottom. |
| `c05_ar_light_320_200_scrolled_finish.png` | AR (RTL) · Light · Scrolled to Finish | **Clean.** Full `✓ المكالمات والرسائل القصيرة: مفعّلة` and full `تم، لنبدأ` primary CTA sit cleanly inside the viewport above the system navigation bar. |
| `c05_ar_dark_320_200_unscrolled.png` | AR (RTL) · Dark · Unscrolled | **Clean — zero text clipping.** Matches AR light geometry and RTL layout in dark theme; top of CTA peeks cleanly at the bottom. |
