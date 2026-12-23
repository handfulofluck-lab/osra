### CI: the Android child app can merge while its staging updates are on hold (#741)
- While `.github/child-android-publish-hold` exists, `main` builds and tests the child app, but the workflow
  publishes nothing to the staging test channel and refuses a promotion to the stable channel.
- Deleting the file in a reviewed pull request lifts the hold, and that merge publishes `main` to the test channel.
