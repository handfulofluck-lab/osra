### Child iPhone — five Ring tests wait for the event itself, tests only (#1744)
- Five tests in `RingRecoveryTests` gave a paused report or a paused alarm 20 task turns to appear.
  `testLateStopResponseCannotClearReplacement` ran out of them once on the macOS runner. They now use the
  helper that waits for the condition for about two seconds and then fails with the name of what never
  happened. No assertion changed.
