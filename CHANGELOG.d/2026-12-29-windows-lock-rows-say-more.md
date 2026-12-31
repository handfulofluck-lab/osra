### Changed
- Windows: three tests of the lock page now say more when they fail. Numbers are typed only when the page is really in front; without that the test is still red and says that nothing was measured. No limit and no check is looser.
- Windows: the test that ends the OSRA service three times now knows a new process by its number and its start. Windows can give a new process the number of the one before it, and the test then missed a restart that had come in time. The time limits are the same.
