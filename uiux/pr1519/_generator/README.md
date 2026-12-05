# Regenerating the #1519 frames

The PNGs one directory up were rendered from PR #1519 head `7f1c7aad` by a golden test, not by hand.

```bash
# from apps/parent-app on that head
cp uiux/pr1519/_generator/frames_801_test.dart test/zz_frames_801_test.dart
flutter test --update-goldens test/zz_frames_801_test.dart
# writes test/frames/pr1519/*.png
```

Two things the harness does that are easy to miss, and without either the frames are worthless:

- **MaterialIcons** must be loaded as a font family, or the Dismiss/Retry buttons render as empty boxes.
- **An Arabic-capable face** (SFArabic here) must be named as a `fontFamilyFallback`, or every Arabic frame
  is tofu: Roboto has no Arabic glyphs and the test host supplies no system fallback.

The 320 px / 200% Arabic frames show a known 40 px clip in the save-error banner; see the PR discussion.
