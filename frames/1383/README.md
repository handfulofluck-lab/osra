# PR #1383 UI/UX review frames

Source: `6216116861f4aa423e18af430b4637fc4c4c31a5` (PR #1383).

These are synthetic Flutter widget frames, not signed-device evidence. Package information is mocked as version `0.1.0`, build `1500`. Insight-sheet frames use the unknown-app empty state with a 48-logical-pixel bottom system inset.

The pack covers About and the empty app-insight sheet in English and Arabic, light and dark, at 390×844 with normal text and 320×568 with 200% text. Filenames use `<surface>-<locale>-<theme>-<viewport>.png`.

Reproduction harness: `apps/parent-app/tool/frames/about_insets_1383_frames_test.dart` on this store branch. From `apps/parent-app`, set `OSRA_FRAME_DIR` to the output directory and run `flutter test --no-pub tool/frames/about_insets_1383_frames_test.dart`.
