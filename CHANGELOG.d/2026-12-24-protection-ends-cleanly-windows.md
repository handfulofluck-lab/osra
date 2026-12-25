### Fixed
- Windows: when the server says that protection has ended, OSRA now lets go of the computer. Lock, pause, wind down, limits,
  blocked apps, paused internet and the web filter end, the proxy setting is taken back, and old commands are thrown away.
  A restart keeps it that way, also without a network. No network, a timeout or any other answer changes nothing.
- Windows: the parent's waiting Unlock now also opens the computer when the server refuses the other data.
- Windows: the end wins over a plan pause. A "paused" answer after the end changes nothing; only running rules bring
  protection back.
