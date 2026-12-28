### OSRA Kids for Android: the CI build no longer runs out of memory (#442)
- The job that tests, lints and builds both versions of the app gets 4 GB instead of 2 GB. It had stopped with "Java heap space" after all unit tests had passed. The app is unchanged.
