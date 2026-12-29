### Child iOS — the ring-timeout tests wait for the effect, not for eight yields (#1764)
- `RingControllerTests.testTimeoutStopsAudio` failed on #1125, a PR that does not touch `RingController`: the
  test gave the controller's timeout task eight `Task.yield()`s and then asserted the audio had stopped, and on
  a busy runner the task had not run yet. It now waits up to two seconds for the stop it asserts, and the two
  deadline tests that had the same shape wait the same way.
- Tests only: `RingController` is unchanged and the pinned test count is the same.
