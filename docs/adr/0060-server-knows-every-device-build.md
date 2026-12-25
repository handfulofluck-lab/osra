# ADR-0060: The server always knows which build each device runs, and the team can ask it

- Status: proposed (PR #1688; for the combined build after 11 Dec 2026)
- Date: 2026-12-11 (UAE)
- Requested by: Karim (11 Dec 2026, 21:43 UAE): "the backend should always know the version the child is running,
  this allows us to know how many of our users are on which versions, this is critical information that might save us
  one day so we must have a way to finding this data without the need for a cable".
- Builds on: [ADR-0034](0034-capability-report-and-version-gate.md) decision 4 and amendment A3
  (`X-OSRA-Client`), [ADR-0057](0057-one-phone-update-test-channel.md) (update channel).
- Work: epic #1682; server #1683, Android #1684, iPhone + Mac #1685, Windows #1686, Parent app #1687.

## Context

On 11 Dec nobody could say from the server whether the Flip4 had moved from Child Full 1719 to 1788. What `main`
(f39ee82) does today:

- Every client can name its build in `X-OSRA-Client: <app>/<version>+<build> (<flavour>)`
  (`services/api/src/lib/clientHeader.ts`). `middleware/clientHeader.ts` stores it on `Device.clientApp`,
  `clientVersion`, `clientBuild`, `clientFlavour` when a **device-JWT** request shows a changed value, and on
  `ParentPushToken` (`clientApp`, `clientBuild`, `clientFlavour`; not the version string) for a parent.
- Who sends it: Android child, both editions, on every API call (`di/NetworkModule.kt:60`); Windows on every call
  (`ApiClient.cs:27`); the parent app on every call (`client_identity.dart:38`); iPhone child on telemetry
  only (`Location.swift:164`; its pairing claim sends no header, `PairingClient.swift:154-156`); the Mac daemon only
  on pairing (`MacDevice.swift:35` into `PairingClient.swift:103`) and heartbeat
  (`Heartbeat.swift:28`).
- Android posts a tamper alert right after an in-place update (`PackageReplacedReceiver`), so the new build
  normally reaches the server within seconds.
- The parent API already returns the four fields (`sanitizeDevice` does not strip them). The parent app does not
  parse or show them.

So the current build is usually **in the database**, but:

1. there is no record of when it changed or what it was before;
2. the header is logged at debug only, so the logs say nothing;
3. there is no approved way to ask "which build is device X on" or "how many devices per build": it takes a
   hand-written database read each time;
4. iPhone and Mac report only on some calls, so a device that is not posting telemetry never reports an update;
5. the Full edition's update check goes to the release channel, so the server cannot tell "did not check" from
   "checked and failed";
6. `Device.osVersion` is written at pairing only and goes stale;
7. the parent cannot see the child app's version.

## Decision

1. **The header stays the single way a client names its build**, and every client sends it on **every**
   authenticated request (closes the iPhone and Mac gaps). Each client also sends one capability report at once on
   its first run after an update. A3 stands: the header is a hint, never a control.
2. **History, written only on change.** A `DeviceClientBuild` row (`deviceId`, `app`, `version`, `build`,
   `flavour`, `osVersion`, `firstSeenAt` in server time) is added in the same transaction as the existing on-change
   update; `Device` gains `clientChangedAt`, `previousClientVersion`, `previousClientBuild`. An unchanged poll still
   writes nothing (the roadmap 5.8 load rule). The newest 50 rows per device are kept. Pairing writes the first row.
   Freshness is the existing `Device.lastSeen`.
3. **One info log line per change**: `client_build_changed` with `deviceId`, `app`, `flavour`, `fromBuild`,
   `toBuild`. Parsed fields only.
4. **The team asks through an ops tool, not an HTTP endpoint.** `services/api/scripts/ops/client-versions.mjs`
   runs as a one-off task with the API's own role; who may run it is decided by AWS IAM (Claude and Codex only,
   per the team's AWS rule). Modes: one device / child / family by id (build, edition, OS, last seen, changed at,
   previous build, last history rows), and a census (device counts by app, edition, version and build, split by
   last-seen age, plus "never reported"; parent installs likewise). A daily `client_version_census` log line carries
   the same counts so the trend is in CloudWatch.
5. **Output is ids and counts only**: no names, emails, locations or content; the tool reads in a read-only
   transaction, and a test fails on any fixture name or email in its output.
6. **Self-update status** (Android Full): the capability report gains an `update` block (`channel`, `lastCheckAt`,
   `lastResult`, `failureCode`) beside `pendingUpdate` (#1646). The release channel stays outside our API.
   *Since 2026-12-25 (#628):* the Mac sends the same block. `build` is new and optional: the build the result is about.
7. **OS version is refreshed** from the capability report.
8. **The parent can find it, quietly.** Karim (11 Dec, 21:45 UAE): "it shouldn't be very visible, might be added
   to check when i click on the 3 dots on the device card". The device card's three-dots menu gains one entry that
   opens the child app's version, build, edition and OS version, with "not reported yet" when empty. Nothing is added
   to the card itself. The UI/UX Bureau rules on the entry and the sheet; wording goes through the Bureaus.

## Alternatives rejected

- **An admin HTTP endpoint.** There is no admin identity in the API today; inventing one puts a new public surface
  on an R3 path for a need only two members have. Revisit when a support console exists.
- **Route the update check through our API** to get a poll record. It would make the API a dependency of every
  update and re-open ADR-0057's channel design. The `update` block gives the same answer.
- **A write on every poll** (`clientReportedAt`). `lastSeen` already says how fresh the device is; a second write
  per poll is the load the 29 Nov test told us to remove.
- **Reading it from logs only.** Logs expire and cannot answer "how many now".

## Costs and limits

- A device that is offline, or whose app was removed, shows its last known build; the tool prints `lastSeen` beside
  it so nobody reads stale as current.
- A modified client can send any header. The census is an operations figure, not a security control.
- Parents without a push token have no row to carry their build; counted as unknown until a parent-install record
  exists (not in this ADR).
- Schema + middleware change: R3, two signers.

## Privacy

App version, edition and OS version are already listed for the child apps in the privacy notice
(`site/privacy/index.html:43,61`). No new category of data is collected; history adds past values of the same
fields. #1683 checks the Windows, Mac and parent-app wording and raises anything missing to the legal pack. The
census is aggregate and internal.

## Falsifiable claims for verifiers

1. Ten identical device requests after a build change produce one history row and one `Device` write in total.
2. A parent-JWT request carrying a child header changes no `Device` row.
3. Every device request from every client carries the header (per-client enumerating test; mutant: remove it from
   one call site).
4. Census total equals the number of `Device` rows; tool output contains no fixture name or email.
5. After an over-the-air update on the Flip4, the tool shows the new and previous build within 2 minutes, no cable.
