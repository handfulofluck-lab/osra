### Parent app — About details and Android sheet insets (#1349)
- Settings now opens an About screen showing the installed OSRA version and build number, with the numeric version/build kept left-to-right in Arabic. The per-app insight sheet respects the Android bottom navigation inset, including its loading, error, empty and populated states.
- The manual Parent AAB release command now enables the same `OSRA_UX_FINAL` screens as CI and the staging APK script. Widget regressions failed before the About and inset fixes and pass afterward; signed-device visual verification remains pending.
