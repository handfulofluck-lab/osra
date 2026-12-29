### Changed

- **The simulated-phone job for OSRA Kids may take 45 minutes instead of 30.** Its tests alone take about
  20 minutes and the build before them 6 to 8, so on a slow runner the job was cut off although all tests
  had passed. No test, row or limit inside the tests changes, and nobody using OSRA sees a difference.
