### CI — an Android test series no longer builds everything twice
- `child-android.yml` takes `emulator_only` for runs started by hand. The `child-android` job is skipped then,
  and also for every `e06_mode`. Pull requests, `main`, the weekly run and a plain manual run are unchanged.
- The run's name says "Emulator only, not a full run", and it can't cancel a full run on the same branch.
  A plain manual run is named "Child Android (full)".
