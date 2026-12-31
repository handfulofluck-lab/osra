### CI: the self-update test's first run expects no phone on the test channel (#1425)
- The first file is installed by hand before any phone is put on `test`, so its run now accepts only the count `0`.
  The second run still accepts only `1`. Every other count is refused.
