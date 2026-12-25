### CI: the publish hold also stops a manual Google Play upload of the child app (#741)
- While `.github/child-android-publish-hold` exists, `Play upload` refuses the child app before it fetches the bundle.
  The parent app and the key check are not affected.
- `Play upload` now runs from `main` only.
