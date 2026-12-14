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
- **First use.** `AppFirstRunReporter` watches the child's foreground window and reports the first time a
  program is opened: the decision key is the normalised full path, falling back to the file name when the
  path cannot be read. System surfaces (`Windows`, `WindowsApps`) are remembered silently, and the agent's
  own executable is never news.
- **Where the window is read.** The foreground sample comes from the per-user tray process, which already
  sends `foreground_sample` over the pipe, and now carries the executable's path and display name with it.
  The service host must not read the foreground window itself: it runs as LocalSystem, observes the service
  desktop, and would never see the child's apps.
- The dedupe key carries the event's first-seen moment, not just the app: unlike a first *use*, two installs
  on different days are two events a parent may want to see.
- **Not in this PR:** Store (Appx) packages are read from the same inventory as registry installs; whether a
  Store app is "installed" or "first opened" is a product decision recorded on #1066, and the reader that
  recognises a Store package is the next slice.
