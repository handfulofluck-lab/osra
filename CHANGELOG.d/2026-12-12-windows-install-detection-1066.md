### Windows agent — tells a parent about a new app, and about the first time one is used (#1066 part C)
- **Installs.** `AppInstallPolicy` holds three rules: **seeded, not inferred** (nothing alerts or is
  remembered before the pairing inventory is recorded, so the first tick cannot page the parent about every
  app already on the machine); **once per package per 24 h**, half-open at exactly 24 h; and **never the
  agent's own package**, so a self-update is not the child's news. The seed drops blank ids and the agent's
  own id, and compares case-insensitively because registry product codes and Store family names differ in
  casing between Windows builds.
- **Installs are appearances, not presences.** The tick compares the inventory with the previous scan it
  recorded, so a package that simply stays installed is not news again when the 24 h window turns over. A
  package that leaves and comes back is news again. A package whose report failed to send is left out of
  the recorded scan, so the next tick retries it instead of losing it.
- **One install is one event, across a retry and a restart.** The moment an appearance was first seen is
  kept on disk; a retry reuses it for both the throttle decision and the dedupe key, so a POST the server
  accepted whose answer was lost lands on the same key. The server collapses that key to one alert (201,
  then 200 with the same id — measured by Codex on a local stack).
- **Both inventories, each read where it means something.** The service reads the machine-wide registry
  (`HKLM`); the child's own `HKCU` is read by the per-user tray and sent over the pipe, because in the
  service host `HKCU` is the service account's hive. The two are kept apart and decided together, and
  every Windows session keeps its own baseline, keyed by the authenticated user's local opaque key — so
  two live sessions cannot replace each other's, a reconnect by the same user keeps its own, and a
  different logon reusing the same session id seeds once and retires the old logon's baseline.
- **A failed read is never a snapshot.** An inventory read that could not finish cannot seed, records no
  scan and replaces no snapshot, so apps it happened to miss do not come back as installs. The tray sends
  nothing at all rather than a shorter list. A new Windows session seeds instead of alerting, because that
  account's apps are not news.
- **A per-user snapshot larger than one pipe frame still travels whole.** It is sent as bounded numbered
  parts under one transfer id, assembled per connected session and cleared when that session disconnects.
  The service replaces the stored snapshot only when every part of a transfer has arrived; an interrupted
  transfer is dropped by the next one, never applied partially, and a conflicting re-delivery of a part
  drops the whole transfer rather than mixing two versions of one snapshot.
- **A failed per-user install report is retried, not lost.** The pending event keeps its first-seen
  moment across an intervening machine scan and a restart, and only a sent alert or reliable evidence
  that the app is gone clears it.
- **First use.** `AppFirstRunReporter` watches the child's foreground window and reports the first time a
  program is opened: the decision key is the normalised full path, falling back to the file name when the
  path cannot be read. System surfaces (`Windows`, `WindowsApps`) are remembered silently, and the agent's
  own executable is never news.
- **A first-use alert carries no local path.** The executable path stays on the device for matching; the
  alert's package id and dedupe key are an opaque, installation-scoped identifier (a salted hash kept
  stable on disk for retries, different on every installation), so a parent's alert never shows an
  account name or a personal folder.
- **The pairing baseline covers installed apps.** At pairing, every installed app whose uninstall entry
  names an executable is recorded as already seen, so an app that was on the machine is silent when it is
  first opened. Entries that name no executable cannot be keyed: they are counted and logged as a count,
  never as a path or a registry value.
- **An update is not a new app.** The same executable name under the same versioned install root is the
  same app, so a browser updating from `…\128.0\chrome.exe` to `…\129.0\chrome.exe` alerts nobody; an
  executable with the same name in an unrelated folder is still news.
- **Where the window is read.** The foreground sample comes from the per-user tray process, which already
  sends `foreground_sample` over the pipe, and now carries the executable's path and display name with it.
  The service host must not read the foreground window itself: it runs as LocalSystem, observes the service
  desktop, and would never see the child's apps.
- **Store (Appx) packages are the next slice** (approved split on #1066): this PR covers classic registry
  installs and first use for any app; a Store app counted as installed in the signed-in child session, and
  not shown again while it stays installed, is a separate acceptance row that must land before the Windows
  closed beta.
