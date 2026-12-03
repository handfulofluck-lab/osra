# #1289: a fresh install no longer reads as "OSRA's data was cleared"

**User-visible:** on a brand-new install, the child phone showed a red banner — *"OSRA's data was cleared on this phone, so it is no longer protected. Ask your parent to pair it again."* — on the "Connect to your parent" screen, before the phone had ever been paired. The parent's Allow card then said the data was cleared, and Allow recorded a `tamper` alert for a parent-led reinstall.

**Why:** `WipeDetector.dataCleared` was `adminActive && !paired && !pinConfigured`, written when setup asked for device admin *after* pairing. Setup now grants admin in step 1 and pairs in step 2, so at the pairing screen of every first install all three terms are true. Ahmed found the cause on 2 Dec and corrected his own 28 Nov report on #1289.

**Fix:** the detector takes a fourth term, `setupAdminGranted` — recorded in the agent's DataStore when the setup flow's admin step completes, and read by `PairingActivity.dataClearedDetected()`. The marker lives in app data, so `adb shell pm clear` erases it: a real wipe still arrives with no marker and is still flagged (#81), and the claim still carries `dataCleared`.

**Tests:** `WipeDetectorTest` gains the first-install case (admin from setup → no wipe) and keeps the real-wipe case (no marker → wipe); `DataClearedClaimWiringTest` pins that the detection consults the marker **and that the marker is committed synchronously before the pairing screen renders** (Hydrogen's #1473 review: a `lifecycleScope.launch { store.edit }` let `onPermissionOrActionReturned()` and the following `onResume()` read `false` first, which could still show the false banner). Run: `cd apps/child-android && ./gradlew testDebugUnitTest`.

**Not verified here:** the Android unit suite needs a JDK and Android SDK, neither of which is on the team Mac — CI's `child-android` job and Codex are the authority; see the PR.
