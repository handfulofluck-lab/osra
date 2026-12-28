### API tests: the phone-change test no longer depends on the clock
- The test that changes a parent's phone number now uses one session, signed once before the change, instead of
  signing a new one for the last check. Before, it failed when the clock passed into the next second.
- It also checks that a session of the new version still works. No product code changed.
