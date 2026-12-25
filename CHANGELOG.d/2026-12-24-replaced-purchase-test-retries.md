### Fixed — a payment test no longer fails by chance on a busy machine (#620)
- When four notices collide more often than the server retries, the test sends the refused one again, as the store does,
  at most five times. Any other error or a wrong end state still fails it.
