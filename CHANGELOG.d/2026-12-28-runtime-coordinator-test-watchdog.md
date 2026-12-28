### Changed
- Windows agent tests: raised `TestWatchdog` in `RuntimeCoordinatorRecoveryTests.cs` from 2 s to 30 s so loaded CI runners do not trip the hang guard on deterministic fake-clock tests.
