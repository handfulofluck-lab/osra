### Child Android — allowed apps and emergency targets survive a cold launch under Lock (#1364)

- A transient framework `android` starting window no longer causes LockActivity to reacquire focus over an always-allowed app or emergency/dialer target before that target becomes active. A blocked app visible during the same transition still raises Lock, and the no-window fallback remains fail-closed.
- Fail-first: `PauseInternetAndLockAllowlist1183Test` ran 9 tests with exactly the new allowed-app and emergency-transition cases failing; the blocked-target control passed. The fixed suite passed 9/9 with zero skips/failures/errors. Full Full/Play gates, independent review and an approved cold-launch device rerun remain required; no device acceptance claim is made here.
