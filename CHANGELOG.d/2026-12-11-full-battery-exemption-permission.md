### Android Full — the battery grant now asks for the real exemption (#1636, Samsung case)
- **What the phone showed:** on the Flip4 (One UI, SDK 36, Child Full 1719) Samsung Settings reports OSRA as
  "Unrestricted" — greyed out, unchangeable, even with the parent PIN — while `dumpsys deviceidle whitelist`
  does not contain OSRA and `isIgnoringBatteryOptimizations` is false. The screen a parent is told to trust
  and the state Doze enforces disagree, and nothing in the app could tell which was true.
- **Why it happened:** the battery step already opens
  `Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, but the **Full** manifest never declared
  `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`. Without the permission Android degrades that action to an app
  *list*, so a parent taps around a list instead of accepting one Allow dialog, and the package never enters
  the `deviceidle` list. An active device admin makes it worse: Settings draws the "Unrestricted" state even
  though the exemption was never granted.
- **What changes:** the permission is declared in `src/full/AndroidManifest.xml` only, so the Full build gets
  the one-tap Allow dialog and the Play artefact keeps the settings-list route. `PlayManifestPolicy` now
  forbids the permission in the Play bundle and `FullMergedManifestTest` requires it in the Full one, so the
  flavour split cannot regress by a library merge or a tidy-up.
- **What this does not fix:** the MIUI path. PowerKeeper still owns the exemption there and the beacon
  detector from #1639 still reports what it can see. Whether the Allow dialog actually adds OSRA to
  `deviceidle` on this specific Flip4 is a device row, not a claim in this change.
- **Proof in this change:** the merged-manifest gates on both flavours. No device run, and this seat cannot
  compile Android locally — the first green is CI's or a verifier's, and the PR says so.
