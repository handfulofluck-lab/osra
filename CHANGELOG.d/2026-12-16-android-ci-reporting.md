### Android lock-screen recovery, focus checks, and CI reporting (#741, osra-security#161)

- Updated CI reporting and focus-transition checks for Android lock-screen instrumentation tests, including targeted emulator rows and switch-off verification tests.
- Tightened the lock-screen recovery guard so resync requires a verified panel marker and post-fallback recovery immediately re-raises and rechecks the lock screen while preserving all active vetoes.
- Kept the build-time-gated API 34 fallback hard-pinned off in every release build (release behavior and distribution are unchanged).
