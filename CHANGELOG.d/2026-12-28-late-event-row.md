### Android child app: the test for a blocked app that comes back no longer depends on the phone's speed (#741)
- **Tests:** The row `ab01_blockedAppBackWhileNoWindowIsNamedIsCoveredAgain` counts its raise from the app's own event. Before, a simulated phone that started the app slowly made it fail although the app was covered. Its limits are unchanged, and so is the app.
