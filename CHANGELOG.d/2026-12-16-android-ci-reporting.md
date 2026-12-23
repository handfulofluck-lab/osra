### Android test reporting and debug shade fallback (#741, osra-security#161)

- Updated CI reporting and focus-transition checks for Android lock-screen instrumentation tests.
- Added a build-time-gated API 34 debug/CI fallback; release builds keep the switch hard-pinned off (release behavior and distribution are unchanged).
