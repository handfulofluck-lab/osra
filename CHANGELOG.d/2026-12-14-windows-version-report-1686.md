### Windows agent — the server knows the running build at once after an update, and the current OS version (#1686, ADR-0060)
- **Header pinned by tests.** Every `ApiClient` call (rules, blocklists, commands, telemetry, activity,
  alerts, bonus receipts) and both pairing calls (`claim`, `poll`) carry `X-OSRA-Client`
  `agent-desktop/<version>+<build> (windows)`. A new row ties the header to the running assembly
  version, so a build bump cannot leave the server reading an old name.
- **Reports at once after an update.** On service start, if the build last accepted by the server differs
  from the running build — first start after pairing, or first start after an in-place update — the
  agent sends one telemetry heartbeat immediately rather than waiting for the 5-minute tick. The build is
  recorded only after the server accepts it, so a failed start report is retried on the next start.
- **OS version rides the heartbeat.** `/telemetry` now carries `osVersion` as the machine reads it, so
  the server's copy does not stay at its pairing value after an OS update (ADR-0060 decision 7; the
  server's `reportedOsVersion` cleans it).
- **Not shipped:** the retired `apps/agent-macos` .NET scaffold is still in the tree (ADR-0036 retires
  it; removal is its own task) and its CI job runs only its tests — nothing packages or publishes it.
