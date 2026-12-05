### Fixed
- Child Android: removing OSRA's device-admin rights (PIN-authorized or not) now sends the parent notice straight from `onDisabled` while the receiver holds the process, not only through WorkManager. An uninstall right after the removal, or a stuck WorkManager network constraint, used to lose the notice (Ahmed's build 1499 fail 5).
- API: the uninstall probe now also wakes quiet devices already marked offline, and probes again on a widening ladder (5, 10, 20, 40, 90 min ... 24 h), so a late FCM `UNREGISTERED` still raises "OSRA was uninstalled".
