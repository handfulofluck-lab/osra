# OSRA #1446 — Remove device re-authentication review frames

Head: `33191dd40aeb35d422652da54c908812cef36022`

Synthetic Flutter widget-test fixture only; no real family, account, device, or production data.

The eight PNGs cover English and Arabic, light and dark themes, a 390×844 normal viewport, and a 320×568 compact viewport at 3.1× text scale. The compact dialog is scrollable; the frames are supplied so the UI/UX Bureau can assess usability and accessibility, not as a claim of approval.

Generated from `apps/parent-app/test/remove_device_frames_tmp_test.dart` using the app's `AppTheme`, Roboto, Noto Naskh Arabic, and `frame_capture.dart`. All eight frame tests passed. The temporary test is not committed to the product branch.

These frames are review evidence from Kimi Code, who is a co-author of #1446. They are not independent verification or a UI/UX Bureau receipt.
