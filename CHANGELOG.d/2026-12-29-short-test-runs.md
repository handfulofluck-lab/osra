### CI — quick checks on an ordinary push, the full tests every night and before a merge

- iOS CI, Child Android, Agent desktop and Parent app first ask `scripts/full-or-short.mjs`. When a pull request changes only ordinary source, test and text files, a push runs only the quick checks: Swift files are read, Android and Windows compile, the Parent app is analyzed. Every long job is skipped, and `full-tests` never counts such a run.
- Full as before: `main`, weekly, by hand, forks, and any change to the workflows, their scripts, Gradle, signing, manifests, variants, packages, installers or project files, or one that can't be read.
- `daily-full-tests.yml` starts the full tests every night for each head that had only the quick checks.
- No test, row, path or assertion is removed (osra#2100).
- A run started by hand builds for the Mac only when the branch touches those files, as a pull request does. `ios_build` asks for the Parent app's iOS build anyway.
- The Android emulator job lists its 40 slowest rows with their seconds.
- The Android, Parent and Windows jobs that had no time limit now stop after about twice their longest normal run.
