### Child app — SOS retry tests fail fast instead of hanging (#1507)
- The two day-long SOS retry simulations in `SosQueueStepTest` and `SosPersistentRetryTest` now fail after 100 runs, so a queue step that never schedules its next attempt breaks the test instead of hanging CI (follow-up to #1513, from K31's review).
