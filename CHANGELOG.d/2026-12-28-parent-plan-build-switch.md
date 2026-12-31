### Parent app — a build setting for the Family plan screen, off (#620)
- The Android store bundle shows the Family plan screen only while the repository variable `OSRA_PLAN` is `true`. It is
  not set, so nothing changes for parents.
- A store build with the screen on must use the production server. Gradle refuses every other one.
