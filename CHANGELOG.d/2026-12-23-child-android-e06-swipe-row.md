### OSRA Kids (Android) — finger-swipe notification-shade test row (#741)
- Added `al01_e06_swipeNotificationShadeCollapsesAndStaysLocked` in `LockEscapeInstrumentedTest` to verify that swiping down the notification shade while locked collapses the shade and returns focus to `LockActivity`, reporting first dismiss-request status, end panel state, and separating unmeasured swipe attempts from measured rounds.
- Added pure JVM unit tests (`E06SwipeRowSummaryTest`) covering round classification, `NOT_MEASURED` accounting, summary CRC32, and shade-dismiss wiring in `AccessibilityMonitorService`.
