### CI — a version to promote can't be given together with an emulator series
- `child-android.yml` started by hand on `main` with `version_code` and also `emulator_only` or an `e06_mode` now fails before anything is promoted, and says why. Until now the version won and the other input was ignored. A version alone promotes as before (osra#2100).
