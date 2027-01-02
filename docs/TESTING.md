# Testing guide

Everything a contributor (human or agent) needs to run, interpret and trust the test story. For *why*
these gates exist, see `docs/adr/0005-adversarial-acceptance-gate.md` and
`docs/adr/0007-engineered-process-controls.md`.

## 1. The layers, and what each one is for

| Layer | Command | Covers | Fails when |
|---|---|---|---|
| API unit + demo database tests | `pnpm --filter @familyshield/api test` | Routes with mocked DB/Redis: auth, rules, devices, alerts, content, contracts; real-Postgres demo-seed migration and scoped cleanup | Logic/contract regressions, duplicate demo owners, or deletion of legitimate families |
| **Adversarial probe** (merge gate) | `node scripts/qa-probe.mjs` | Tries to **break** documented invariants against a live stack | Any invariant is violable |
| Live end-to-end | `node scripts/e2e.mjs` | The intended user journey (pair → rules → alerts → commands → export) | Wiring breaks on a real stack |
| Flutter | `cd apps/parent-app && flutter pub get && flutter analyze && flutter test` (needs `C:\KARIM\tools\flutter\bin` on `PATH` — §2) | Dashboard, rules editor, providers, light/dark design tokens and contrast, layout at 320×568, English/Arabic localization (ARB key parity + every translated screen in Arabic/RTL at 320×568) | UI/contract regressions, a missing Arabic string, an RTL overflow |
| Android JVM | `cd apps/child-android && ./gradlew testPlayDebugUnitTest testFullDebugUnitTest` (ADR-0016: two flavors, both must stay green) | Rule engine, counters, monitored apps, HMAC signing logic, flavor manifest difference, **the merged manifest** of both flavours (ADR-0021) | Agent logic regressions, a Play build that gained the notification permission or any Play-forbidden permission **through a dependency's manifest** |
| Android emulator escape | `cd apps/child-android && ./gradlew :app:connectedPlayDebugAndroidTest` (CI job `child-android-emulator`, API 34 KVM, #741) | On-device child-escape instrumentation tests for the Parent PIN gate (`PinGateEscapeInstrumentedTest`, 5 tests), Ring (`RingEscapeInstrumentedTest`, 4 tests), Device Lock (`LockEscapeInstrumentedTest` row `AL01`, 6 tests), Blocked App (`BlockEscapeInstrumentedTest` row `AB01`, 5 tests), Cross-Gate Handoff (`CrossGateEscapeInstrumentedTest` row `AB05`, 2 tests), Ring Edge Cases (`RingEdgeEscapeInstrumentedTest` row `AR06`, 2 tests), Bedtime Lock (`BedtimeEscapeInstrumentedTest` row `AT01`, 2 tests), Settings App Info Tamper Guard (`TamperGuardEscapeInstrumentedTest` rows `AS01`/`AS05`/`AS06`, 2 tests), Child SOS (`SosEscapeInstrumentedTest` row `AQ01`, 1 test), Ring Audio & Rotation (`RingAudioEscapeInstrumentedTest` rows `AR04`/`E14`, 2 tests), PIN Brute-Force & Auto-Clicker (`PinBruteForceEscapeInstrumentedTest` rows `AG02`/`AG03`, 2 tests), Developer Options (`DeveloperOptionsEscapeInstrumentedTest` row `AS11`, 2 tests), Offline & Low-Battery Survival (`OfflineAndBatteryEscapeInstrumentedTest` rows `AO01`/`AO02`, 2 tests), and Paired Child Home / Re-pair PIN Gate (`PairingTamperEscapeInstrumentedTest` row `AY01`, 1 test) | Any child-escape regression in `TamperGuardActivity`, `PinLockout`, `RingActivity`, `Ringer`, `LockActivity`, `BlockActivity`, `SosActivity`, `PairingActivity`, `RuleRepository`, or `AccessibilityMonitorService`, or fewer than 38 executed tests |
| Windows (xunit) | `cd apps/agent-desktop && dotnet test tests/FamilyShield.Agent.Tests -c Debug --nologo && dotnet test tests/FamilyShield.Agent.Tests -c Release --nologo` | Configuration isolation, enrollment boundary fencing, coordinator lifecycle recovery, service/tray supervision, per-session pipe, web filter decisions and settings, process/screen-time/tamper logic, pairing and capabilities | Agent logic regressions |
| AI engine | `cd services/ai-engine && pytest tests -q` | Classifier + API smoke (skips what is absent) | Classification/API regressions |
| iOS + shared macOS core | `.github/workflows/ios-ci.yml` (macOS runner) | Native macOS SwiftPM build + test discovery + tests; iOS SwiftPM and simulator builds | Swift compile/behaviour regressions, or a portable test excluded from macOS |
| **Hardware** (device) | section 5 | Crash-loop, FGS start, location upload, overlays | Anything the emulator cannot show |

The Android emulator job has 75 minutes for setup, build, instrumentation and reporting together.
The emulator still has 300 seconds to boot. A job timeout leaves the run incomplete, even if the last
test printed a pass. Check the final instrumentation summary and the job result before reporting success.

For persistent visible-chat continuity (#1800, ADR-0064), run the focused suites from `apps/child-android` with JDK 17 and `ANDROID_HOME` set:

```bash
./gradlew.bat testFullDebugUnitTest testPlayDebugUnitTest \
  --tests 'com.familyshield.agent.social.PersistentCaptureStateTest' \
  --tests 'com.familyshield.agent.social.PersistentCaptureAdmissionTest' \
  --tests 'com.familyshield.agent.social.ConversationCapturePolicyTest' \
  --tests 'com.familyshield.agent.social.SocialCaptureTest' \
  --tests 'com.familyshield.agent.social.GenericWindowContinuity1721Test' \
  --tests 'com.familyshield.agent.SocialScanQueueFlushTest' \
  --tests 'com.familyshield.agent.NotificationCapturePolicyTest'
```

These cases cover restart redraws, appended identical messages, different contacts and days, scroll-by-one repeats, post-restart repeated last lines, active-batch and queue-lock invalidation races, corrupt storage, 200/5,000/7-day/32 retention bounds, pause/opt-out/re-pair invalidation, permanent-marker routing, durable-admission ordering, and tombstone failure recovery. `ConversationCaptureFileStore` takes the target **file**, not its parent directory; integration fixtures must pass the same `visible-capture-v1.bin` path they assert. Anonymous-window records are deliberately not restored because Android window IDs and process-local generations are not durable visit identities; their possible restart duplicates are a fail-open control. JVM tests inject deterministic HMAC, file fakes, and suspension controls: they do not prove real Android Keystore behavior, real chat accessibility trees, actual process death, or handset performance. Claude must schedule a separate leased-device row for those claims; do not convert a green JVM run into handset evidence. The double-write-failure fixture proves in-process re-admission only: pause/opt-out has no durable generation, so a restart after both tombstone and blanking fail remains a documented recovery limit.

For the 12-app Social monitoring catalog (#1037), run `flutter test test/social_screen_test.dart test/setup_monitoring_test.dart`. The tests pin the shared Android package mapping, missing-key ON behavior, installed-first grouping, usable collapsed controls, onboarding preselection, Select all, and one-time banner persistence. To generate the UI/UX Bureau's 320 px / 200% EN and AR frames, set `OSRA_FRAME_DIR` to a scratch output directory and run the same command; `test/frame_capture.dart` writes `social-*.png` and `onboarding-*.png` only when that variable is set, so ordinary test runs have no filesystem side effects.

For the P-20 daily-limit request, run `flutter test --dart-define=OSRA_UX_P20=true
test/time_request_actions_test.dart test/time_request_frames_test.dart` from `apps/parent-app`.
Run the same tests without the define to check the fallback. An opt-in `OSRA_FRAME_DIR`
captures the card and detail at 390 px and 320 px with 200% text in English and Arabic.
The fixture checks title wrapping, the Screen time label, both clock settings, localized
clock direction, and 48 dp tap targets. For device evidence, send an Android daily-limit request
in a paired test family, approve it once, and confirm the child receives the grant. A
separate decline should close the request with no new bonus.

For scheduled digest claims (#93), run `OSRA_REQUIRE_DATABASE_TESTS=1 pnpm --filter @familyshield/api exec vitest run test/digest-claims-db.test.ts test/email.test.ts`
with the dedicated loopback `OSRA_TEST_DATABASE_URL` described below. The database test creates
and drops its own schema and captures mail in memory. Two families on the last Sunday of an
ISO week need two new claims between them. The following tick must attempt zero inserts.
The unit tests cover batching, a lost insert race and a failed claim lookup.

For family-local screen time (#1712), run `test/insights-daily-extra-time-db.test.ts` with
`OSRA_REQUIRE_DATABASE_TESTS=1` and the dedicated loopback database described below.
The test advances UTC+3, UTC+4 and UTC+8 families across local midnight and verifies the same
durable totals in Home, Screen time and Insights. It checks the default UTC family's automatic
fill through login and through the authenticated, owner-only app-start setter, plus
UTC history, custom school days and reset before the first upload of the new day.
The companion client tests and device comparison are tracked in #1731.

Run the iOS launch classifier fixtures with
`bash apps/child-ios/scripts/test-classify-launch-failure.sh`. A failure log that contains
both an explicit target-app crash and a simulator launch error or runner stall is ambiguous
and fails without a retry.

`test/demo-seed-cleanup.test.ts` runs against real PostgreSQL in CI, where
`OSRA_REQUIRE_DATABASE_TESTS=1` makes a missing database configuration an error. Local runs without
`OSRA_TEST_DATABASE_URL` report these three integration rows as skipped. To include them, point that
variable at a dedicated `osra_test_*` database on loopback, with trust-only local authentication and
`psql` on `PATH` (or set `PSQL_BIN`). The harness rejects remote hosts, other database names and URLs
with passwords, runs the real migrations, seed and cleanup, and leaves an empty schema. Never point it
at a shared, staging or production database.

For location freshness (#1867), run `test/location-freshness-db.test.ts` with the same database
settings. It uses the isolated `location_1867` schema and checks ten concurrent retries, a full upload of
500 positions sent three times at once (499 rows, one geofence alert), an upload whose alert meets a
temporary fault (503, nothing kept) or a lasting one (201, only that alert is missing), a place deleted meanwhile, legacy rows, device scope, server arrival
times and an uncached latest-position response. Taking out the device lock (`storeOneUploadAtATime`) must turn red.
The test does not require a handset or staging access.

`test/social-feedback-db.test.ts` is a second, independently destructive integration suite for #1065. It
requires the exact loopback database name `osra_feedback_1065`; CI creates that database in `api.yml` and
sets `OSRA_FEEDBACK_DATABASE_URL`. For a local run, create that dedicated database once, then run:

```bash
createdb -h 127.0.0.1 -U postgres osra_feedback_1065   # once; skip when it already exists
OSRA_FEEDBACK_DATABASE_URL=postgres://postgres@127.0.0.1:5432/osra_feedback_1065 \
OSRA_REQUIRE_DATABASE_TESTS=1 \
pnpm --filter @familyshield/api test -- test/social-feedback-db.test.ts
```

**Every run drops and recreates the `public` schema in `osra_feedback_1065`.** The suite installs migrations
through 0042, inserts valid, consent-revoked and orphaned `SocialEvent` rows, and upgrades to 0043. It checks
that only the already-orphaned row is deleted, no `SocialEventOrphan` table exists, and valid and
consent-revoked events survive. The migration's NOTICE is count-only; Prisma's CLI suppresses PostgreSQL
NOTICEs, so the suite verifies zero remaining orphans and also checks that deploy output has no ids or message
text. The suite also races different first verdicts and verifies both event and child deletion cascade to
votes, then removes its test rows. Never substitute another database name, a remote host, or a
shared/staging/production URL. Without the variable the file skips locally; with
`OSRA_REQUIRE_DATABASE_TESTS=1`, a missing variable is deliberately an error so CI cannot skip it.
Production application of 0043 belongs only in the approved post-snapshot apply window, documented in the
PR; this local procedure performs no AWS operation.

For device command and alert recovery (osra-security#301), run from `services/api` with a disposable
loopback PostgreSQL 16 database named `osra_test_*` and a disposable Redis server. Use IP literals
on loopback only, without passwords, query strings or fragments. Redis uses its default database.
Set `OSRA_TEST_DATABASE_URL`, `OSRA_TEST_REDIS_URL` and `OSRA_REQUIRE_DATABASE_TESTS=1`, then run
`pnpm exec vitest run --maxWorkers=1 --minWorkers=1 test/nightly-recovery-db.test.ts`.
The suite creates and migrates a unique schema, then drops that schema at teardown. Two test workers
exit by design with status 83 and 84. Push and mail are simulated. The concurrency checks use
PostgreSQL blocker information to establish wait order. Run them with the owner of the disposable
database. Remove the temporary services afterward. Passing these checks does not establish delivery
on a physical phone.

For flagged chat direction (#1708), the same PostgreSQL suite verifies migration
`0066_social_event_direction`: older rows remain null, inbound and outbound can be
stored, and PostgreSQL rejects other values. In `test/social.test.ts` verify single
and batched agent scans and the authorized Social Events response. Only an explicit
inbound or outbound value sets `flaggedDirection`. An older client, an unknown value
or an older row still returns a flagged line with null direction. Each grouped
event has its own direction. In `test/social-alert-window.test.ts`, the alert's
metadata keeps the direction when all flagged lines agree and uses null when
any line is unknown or the group is mixed, including deferred observations.
Run this migration in its own staging cut after
`0065_family_local_usage_calendar` and after the #1721 conversation-matching change.

For the connection pool after a database failover (#1503), run `test/db-pool-failover-db.test.ts` with a loopback
`OSRA_TEST_DATABASE_URL` and `OSRA_REQUIRE_DATABASE_TESTS=1`. It puts a small TCP relay between Prisma and Postgres and
silences the open sockets, as a failover does. It only runs `SELECT`s. Its mutant (closing the client in use) is named in
the file. It doesn't replace the drill on RDS in `docs/ops/runbook-rds-failover.md`. `test/db-pool-ceiling.test.ts` counts
the clients a process holds when closes never finish, with a stand-in client and a fake clock. It needs no database.

For the Prisma model drift reconciliation (osra-security#180), `test/prisma-drift-guard.test.ts` is an offline guard over the 19 corrected declarations in `prisma/schema.prisma` (nine `gen_random_uuid()` ID defaults, seven `onDelete: Cascade` and three `onDelete: NoAction` relations). With a dedicated, disposable loopback shadow database URL in `OSRA_SHADOW_DATABASE_URL` (database named `osra_shadow_*`, trust-only, never aliased to `OSRA_TEST_DATABASE_URL`), run `test/prisma-drift-guard-db.test.ts`: it requires `prisma migrate diff --from-migrations prisma/migrations --to-schema-datamodel prisma/schema.prisma --shadow-database-url <url> --exit-code` to exit 0 with zero differences on all tables. With a dedicated loopback `OSRA_TEST_DATABASE_URL` and `OSRA_REQUIRE_DATABASE_TESTS=1`, run `test/prisma-erasure-and-id-defaults-db.test.ts`: synthetic `eraseChildData` leaves zero rows for the child and an unrelated family untouched, a family with a live child is refused under NO ACTION, the inline-consent transaction reuses the DB-generated child id, omitted-ID `createMany` writes get canonical UUIDv4 ids, and an explicit-ID control keeps its supplied id. The erasure suite drops its own schema afterward. Local prerequisites for both opt-in suites: pre-create the `osra_test_*` and `osra_shadow_*` databases with `createdb`, use an explicit role in the URL (for example `postgres://postgres@127.0.0.1:<port>/osra_test_180`) that holds `CREATE` on both databases, build the workspace packages and run `pnpm --filter @familyshield/api exec prisma generate` first. CI (`api.yml`) provisions `osra_shadow_ci` and sets `OSRA_SHADOW_DATABASE_URL`; under `OSRA_REQUIRE_DATABASE_TESTS=1` a missing shadow URL fails the drift guard instead of skipping it. Windows-only test-process note: under the pnpm layout, if the generated Prisma client cannot resolve `@prisma/client/runtime/library.js` when Vitest loads the erasure file, set `NODE_PATH=node_modules/.pnpm/node_modules` for that test process only — no repository file changes; CI on Linux does not need it.

For server-owned social monitoring provenance (#1899, ADR-0066), run
`pnpm --filter @familyshield/api exec vitest run test/monitoring-setup-origin.test.ts test/social-monitoring-origin-migration.test.ts`.
These cover seeded/submitted/unknown reads and transitions, revision-zero first saves,
marker/version validation, device GET and Redis publish stripping, and the column-only
migration. With a dedicated loopback `OSRA_TEST_DATABASE_URL`, also run
`OSRA_REQUIRE_DATABASE_TESTS=1 pnpm --filter @familyshield/api exec vitest run test/monitoring-setup-origin-db.test.ts`.
The database suite upgrades a synthetic pre-0070 schema without changing its social map,
then races two different first PUT and PATCH writes: exactly one 200, one 409, one persisted
choice, one version-1 row and one agent-safe publish. It drops its own schema afterward.
No live migration or deployment is part of this test.

For grouped social and gaming chat alerts (#1905), run
`pnpm --filter @familyshield/api exec vitest run test/alert-ack-broadcast-1515.test.ts test/social-alert-window.test.ts`.
Send `POST /v1/alerts/:id/ack` with `{"seenCount":2}` after the displayed row
advances from two observations to three. Expect HTTP 409 (`alert_changed`),
the current unreviewed alert with the usual permission filtering, and no
clearance broadcast. Confirm the third line remains eligible for its summary.
The count must match in the database update itself. Removing the count predicate
must fail the stale social and gaming cases. Retrying the same successful review
must leave the broadcast count at one. Requests without a body retain the
legacy behavior. Verify the API guard on the target environment before releasing
a Parent client that relies on it. Older servers may ignore the count.

For the Parent feed replay regression (#1908), run
`flutter test test/alert_review_replay_test.dart` in `apps/parent-app`.
The test holds a periodic read while the provider refresh completes, then
reverses their order. A reviewed social or gaming alert must stay reviewed
when a delayed response repeats the same version. A larger group must reopen.
Check both the P14 unread dot and the legacy feed tile. Neither read should
send a review request. This fixture uses a fake API and does not establish
which backend version is deployed.

A green unit suite is **not** evidence that an invariant holds — that is what the probe is for. A green
probe is **not** evidence that a feature works on a phone — that is what hardware verification is for.

**CI runs one step more than this table does** (`.github/workflows/api.yml` and `parent-app.yml`, split out of `ci.yml` on 2026-10-24; re-read against
the gates on 2026-10-18), so a row below is the floor, not the gate:

| Suite | The step CI adds |
|---|---|
| API | `pnpm --filter @familyshield/api exec prisma generate` **before** `pnpm --filter @familyshield/api run build` and `run test` (`api.yml`) — CI's own step comment records that `pnpm install` did not create the client (`api.yml:68`), so the generate is a step, not an assumption. In a fresh worktree, generate first, every time — **and build the workspace packages first**: `pnpm --filter @familyshield/crypto --filter @familyshield/shared-types build` before the suite, or 18 of the 39 test files fail to *load* (`Cannot find package '@familyshield/crypto'`) and the run looks like a red tree with 235 of 510 tests collected. Measured on `main@78cca79` from a clean worktree on 2026-10-23: without the build, 18 files failed to load; with it, 510/510 |
| Flutter | the row's three commands are `parent-app.yml:46-48`; CI then runs `flutter build appbundle --release` and greps the AAB manifest for `android.permission.INTERNET` (`:73-78`) |
| Android JVM | the two test tasks plus `assemblePlayDebug assembleFullDebug assemblePlayRelease assembleFullRelease` in one invocation (`child-android.yml:65`), then **`node scripts/check-merged-manifest-gate.mjs`** (`:72` — fails the job if the merged-manifest gate skipped, failed or lost a named assertion), then `aapt2 dump badging` of **both** release APKs (`apk/<flavour>/release/app-<flavour>-release.apk`) for `targetSdkVersion:'35'` and both network-security configs (`:76-94`); each check fails the job, and so does an APK upload that finds no files (`:103`). Until #361 that step read `apk/release/app-release.apk`, which has not existed since the flavours landed, and its `grep -q … && echo` guards could not fail, so it passed while checking nothing. The gate reads `app/build/intermediates/merged_manifests/<flavor>Debug/**/AndroidManifest.xml` **and** `<flavor>Release/**/AndroidManifest.xml`; the test tasks depend on all four merges (`app/build.gradle.kts`). Since #170 the release half asserts that `android:testOnly` is absent |
| Windows | Tests in both Debug and Release, then publishes `src/OSRA.Service` and `src/OSRA` co-located as self-contained win-x64 hosts. `actions/upload-artifact@v4` uploads `OSRA.Windows-W1-unsigned` with `if-no-files-found: error`; a separate step requires `OSRA.Service.exe`, `OSRA.exe` and `OSRA.Agent.dll`. See §4's W1 build guide below |
| AI engine | `pip install -r requirements-dev.txt` first (`ai-engine.yml:39`) |

A change is not done on the strength of a locally green suite whose build step was never exercised: the
release-assembly step is where a release-only failure lives.

For Android Child CI test reporting (`handfulofluck-lab/osra-security#161`), `.github/workflows/child-android.yml`
runs `python3 ../../scripts/run-e06-2004-rows.py`, which defaults to wrapping the emulator instrumentation suite with
`python3 ../../scripts/extract-e06-diag.py --inject-run-arg -- ./gradlew :app:connectedPlayDebugAndroidTest --console=plain`
followed by `python3 ../../scripts/report-e06-switch-off.py`, and supports `workflow_dispatch` `e06_mode` targeted rows
(`forced20_on`, `forced20_off`, `launcher_tap20`, `swipes100`, `vetoes5`).
A series that needs only the emulator is started with `-f emulator_only=true`; an `e06_mode` does it by itself.
Such a run skips the `child-android` job, says "Emulator only, not a full run" in its name, and never counts as
the green full run before a merge.
The wrapper generates a per-run 128-bit hex argument (omitted from the extracted report; carries no
identifying data even if Gradle logging is raised to `--info`), preserves the Gradle exit code on every
error path, and emits at most one complete, closed-grammar, CRC32-checked multi-line frame. Verify offline
with `python3 -m unittest scripts/test-extract-e06-diag.py scripts/test-report-e06-switch-off.py -v` and
`cd apps/child-android && ./gradlew :app:testPlayDebugUnitTest :app:testFullDebugUnitTest --tests "com.familyshield.agent.security.E06ShadeDiagnosticsTest" --tests "com.familyshield.agent.services.ShadePolicyTest"`.
Release builds keep the fallback switch hard-pinned off; further context stays in `handfulofluck-lab/osra-security#161`.

For localized invitation and digest emails (#796), run `pnpm --filter @familyshield/api exec vitest run
test/email-localization.test.ts test/email.test.ts --maxWorkers=1 --minWorkers=1`. The 52 tests cover four
inviter/family-name combinations, whole-sentence roles, a missing display name, HTML `<bdi>` and text
LRI/PDI isolation, Arabic plural rows for 0/1/2/5/11/100 minutes and digest periods, whole-word app-minute
forms for 0/1/2 minutes, zero-activity and busy children, and real English singular/plural forms. The route
test proves missing rows never become "A parent" or "the your". Plant the raw role, the old family fallback,
a broken plural row and missing isolation; each owning test must fail before restoration. No live mail is
sent. Mail-client/RTL picture evidence is separate from these unit and route tests and is not implied by them.

For alert titles (#2167), run `node scripts/check-alert-titles.mjs --selftest` and then without the flag; both run on
every PR in workflow-lint. It reads each file that sends a tamper alert (server, Android, iPhone, Windows) and fails for a
type that has no title of its own in the Parent app's `alertTitleFor` and is not on the script's short list of types
that keep the generic title. Take `setup_incomplete_permissions` out of `alertTitleFor`: it must fail.

For server alert localization metadata (#1148), run `pnpm --filter @familyshield/api test --
test/alert-body-keys.test.ts test/alerts.test.ts test/push.test.ts
test/blocked-attempt-grouping-1222.test.ts test/device-setup-one-notice-1208.test.ts
test/device-repair-and-status.test.ts test/device-setup-transitions.test.ts`. The rows prove that explicit
valid keys win, unkeyed categories receive a Parent-owned default, English compatibility bodies survive,
malformed explicit keys still cost only the key, and device replacement/setup notices retain their required
params on both insert and in-place update. The blocked-attempt row plants a client search key on an app-blocked
alert: creation and the next grouped update must both restore the server key. The AST row plants `title` or
`body` on any `PushMessage`: it must fail even when the value is `alert.title` rather than a string literal.
The push rows distinguish the quiet informational agent-update notice from setup completion and
warning/critical tamper. These tests do not prove translated rendering: run the Parent seven-catalog parity,
iOS `PUSH_ALERT_TITLE`/`PUSH_ALERT_BODY` resource and localized alert-detail suites from the Parent integration
before treating the end-to-end localization row as complete. No real push, mail, handset or production data is
used.

For bedtime/school-hours overlap validation (#642), run `pnpm --filter @familyshield/api test --
test/rules-overlap.test.ts test/rules.test.ts`. The five focused fixtures plus the existing rules suite
prove that 21:00–06:30 does not meet 08:00–15:00 on weekdays; 09:00–10:00 against weekend school hours is
refused with `schedule_overlap` and both windows; PUT and PATCH share the typed error; `days: []` means no
school days and saves; and legacy `allowOverlap` compatibility remains. Plant `if (schoolHours.days.length >
0) return null` to skip every nonempty schedule: the weekend refusal must go red, then restore the guard.
The parent-facing message is separate follow-up #801; this API suite adds no user-facing text.

For family-plan entitlements (#619), run `pnpm --filter @familyshield/api test -- test/entitlement.test.ts test/plan-gate.test.ts test/family.test.ts test/billing.test.ts test/rules.test.ts test/rule-sync-plan.test.ts test/grant-script.test.ts test/review-811.test.ts`. The rows cover hash-only purchase persistence, replay and cross-family binding refusal, latest-expiry/tie selection, store grace and hold through the 67-day lost-push ceiling (66d23h eligible, 67d1h lapsed, next local 10:00), null-expiry refusal, immutable lapse time after repeated verification, serialization retry, the 23:00-to-local-10:00 lapse and DST, owner/guardian/invite response shapes, exact `402 plan_required`, and filtering on agent reads and every publish path. `PREMIUM_FEATURES` starts empty until the maintainer's M3 decision; tests add one temporary field and restore it in `finally`. Migration `0034_family_entitlements` runs in the isolated demo-database suite described above, never against a shared database.

The maintainer-only finite grant command is `node services/api/scripts/billing/grant.mjs --family-id <uuid> --expires-at <ISO8601> --reason <reason> --secret-name <name> [--profile <name>] [--region <name>]`. It requires a future expiry no more than 366 days away, reads the database connection secret into memory with the AWS CLI, and writes no public route or lifetime grant. The raw store reference and database credentials are not logged; database credentials go to `psql` through its environment, not command arguments. K31's tests inject fake AWS CLI and SQL boundaries and make no AWS, store or real database call. `test/grant-script.test.ts` proves invalid expiry is refused before AWS is called.

For the location-history query contract (#869), run
`TZ=UTC flutter test --concurrency=2 test/location_history_query_test.dart test/location_404_test.dart`,
then `TZ=Asia/Dubai flutter test --concurrency=2 test/location_history_query_test.dart` from
`apps/parent-app`. The new test inspects the real provider request: both bounds must carry UTC `Z`,
the start must represent the parent's local midnight converted to UTC, and the end must fall within
the request's measured time interval. It tolerates a midnight crossing. Removing either `.toUtc()`
must fail its UTC assertion; constructing UTC midnight must fail the local-day assertion on a
nonzero-offset host. The existing API route row in `services/api/test/geofence.test.ts` independently
covers accepted UTC/Z history bounds. These are fictional transport fixtures, not evidence that a
child uploaded a point, Locate completed, or staging C5 passed. Keep #869 open for current-build
runtime evidence; #871 owns the shared friendly-error and Retry UI.

For the parent map after a dropped live connection and the age of a shown position (#1867, #1357), run
`flutter test test/location_reconnect_1867_test.dart test/freshness_ticks_1357_test.dart test/location_p13_test.dart test/ios_location_resume_test.dart`
from `apps/parent-app`. The reconnect rows open a loopback WebSocket and fake the HTTP routes. The
missed position is never announced over the socket: expect one extra latest-location read for the watched
child after the reconnect, none for an unwatched child, a failed retry, a first connection or a session that
ended, and no Locate command. On Windows the client can be ready before the server's accept callback, so the
row waits up to three seconds for it. The age rows move only the clock: "Updated just now" must count up
on an open screen, turn to the warning after 30 minutes, and read the clock again when the app comes
back. Removing the timer or the resume listener must turn them red. After ten failed tries an
open app tries once a minute, a hidden one not at all; coming back to the app reconnects, on Android only when
the connection is down. For pictures set `OSRA_FRAME_DIR` and run `test/location_freshness_frames_1867_test.dart`. The guard for a pending reconnect timer
is defensive and has no red row. None of this proves how old a position is on a real phone: that needs
the fix, upload and shown times from a handset (§5e).

For the child card’s saved-place labels and pin action (#984), run
`flutter test test/child_location_row_test.dart test/child_location_view_test.dart test/ltr_isolates_test.dart test/p07_home_screen_test.dart test/family_map_l10n_test.dart`
from `apps/parent-app`. The widget checks cover the exact reported pin, expiry of saved-place labels,
permission refusal, the fallback address, and distinct saved and live map pins at large text sizes. Device map tiles and provider availability require a separate handset check.

For composite numeric values in Arabic RTL, run `flutter test test/ltr_isolates_test.dart` from
`apps/parent-app` (#751). It renders the real latest-location, location-history (with and without a
timestamp), dashboard, map-sheet, call/SMS and bonus-time widgets with an Arabic `Locale` and
`TextDirection.rtl`, and checks the exact LRI/PDI-delimited values plus the localized accuracy unit.
Removing any one of the seven `ltrIsolate` calls must turn its corresponding row red. These are widget
tests, not a phone run; no device claim or API access is used.

For rules save compatibility (#951), run
`flutter test test/rules_editor_limits_test.dart test/content_safety_test.dart test/installed_apps_picker_test.dart`
from `apps/parent-app`. A saved, overlapping school schedule must survive an unrelated app edit.
The editor sends a PATCH with the changed fields. A newly edited school window is still sent in
full for server validation. App and YouTube edits leave the rest of the ruleset in place, and
an empty school-day list stays empty on load. On staging, save and read back one app, web and
YouTube edit on the signed parent app before marking the handset row passed.

For Social sender and concern labels (#1135, #1138), run `flutter test
test/social_alert_detail_test.dart test/social_screen_test.dart test/localization_test.dart` from
`apps/parent-app`. Cover missing sender, saved name, profile name and a number-only label.
Confirm the approved concern tags render as readable chips at 320 px and 200% in English
and Arabic. On the signed parent app, open the alert and then the matching Social concern.
The system notification remains generic.

For the open Social list refresh (#1136), run `flutter test test/social_activity_refresh_test.dart
test/social_screen_test.dart test/realtime_refresh_test.dart test/foreground_push_test.dart` from
`apps/parent-app`. The tests verify foreground Apple notifications, app resume, a notification tap,
per-child realtime alerts and pull-to-refresh on a short list. For the signed iPhone row, leave the
Social tab open and send a synthetic message that adds a concern. Confirm the new card appears while
the app is open, after a background/resume, and after opening a notification and returning to Social.
Repeat with a pull gesture and record the Parent build and child build.

For child activity in Insights (#1349), run `flutter test test/insights_v2_test.dart
test/social_screen_test.dart test/call_rows_45_test.dart` from `apps/parent-app`.
The Calls & texts disclosure sits near the Insights date picker and loads only
when opened. Changing the date window checks the same child with the corresponding
start date. Tap a call or SMS in Activity timeline and confirm the disclosure opens
in Insights. On the Social tab, verify that the monitoring settings, concerns and
trusted contacts remain accessible and opening the tab makes no calls or SMS query.
On both signed Parent builds, include the guardian without Social access.

For recorded versus attributed time in Insights (#1058, #1935), run
`flutter test test/insights_attribution_1058_test.dart` from `apps/parent-app`. It covers the
headline, the discrepancy line, the unavailable note, the selected-category totals, the donut
semantics and the 320 px / 200% layout in English and Arabic. These are widget and semantics tests
only, so the screen-reader check waits for the next signed Parent pair (AGENTS.md §6.6, R2 device
row): use TalkBack on the Android Parent build and VoiceOver on the iPhone, in English and Arabic.
Open Insights for a child whose recorded time is above the time attributed to apps. The headline
and the discrepancy line are each read once. The donut centre reads "caption, value" once, and
when text is at 200% the caption below the ring is not read a second time. The usage ring is
skipped as decorative. The trend card reads one peak-and-average summary. Each category pill reads
as a selectable button with its share. Record both build numbers with the result.

For Arabic and Latin list separators, run `flutter test test/localized_list_test.dart` from
`apps/parent-app` (#794). Its nine tests cover the shared splitter and real Arabic-locale widgets for
allowed/blocked domains, routine blocked/allowed apps and digest recipients. Each field saves both
`a.com، b.com` as two items and `a.com, b.com،c.com` as three; the helper also covers both semicolon
families, line breaks, empty items and direction marks. Replacing any one of the five field calls with a
raw Latin `.split(',')` must turn its owning row red with `['a.com، b.com']` instead of two items.
Disabling direction-mark removal on blocked domains must turn its dedicated row red. The real API Zod
validation row is in `services/api/test/reports.test.ts`: a digest recipient containing RLM gets 400 and
no preferences write. These are network-free widget tests and an injected API test, not a phone run.

For alert-to-concern navigation (#1140), run `flutter test test/social_alert_detail_test.dart
test/social_screen_test.dart` from `apps/parent-app`. The regression gives the same app
two flagged events, uses the older one as the alert's origin, and verifies that only
its preview opens. Also verify that a missing exact preview never substitutes another
event from the same app. On a signed parent build, confirm this flow in Social activity
and verify that the system notification still shows the generic alert.

For the P-15 direct preview (#1349), run `flutter test test/alert_detail_p15_test.dart`
from `apps/parent-app`. Confirm the alert detail shows the linked flagged message and
its attached context. A second event with the same app and contact must stay out.
An uncertain chat shows only the flagged excerpt, a missing event ID makes no Social
request, and a Social permission denial hides the preview. Verify the same detail
when opened from the alert list and a generic notification on the signed iOS and
Android Parent builds.

For the Android Parent About and inset parity fixes (#1349), run `flutter test
test/about_and_insets_1349_test.dart` from `apps/parent-app`. The first test opens
Settings → About through the shipped router and checks the mocked installed version
and build number. The Arabic case requires the version/build to carry the existing
LTR isolate, so removing `ltrIsolate` fails it. The final case opens an unknown app's
insight sheet with a 48-pixel bottom system inset and requires its placeholder to end
above that inset. Removing the Settings row or the sheet's SafeArea makes the corresponding test fail. On a
signed Android Parent build, check the installed version/build and the sheet in
English and Arabic, light and dark, with gesture and three-button navigation.

For initial setup alert holding (#1127, ADR-0047), run `test/device-setup-policy.test.ts`,
`test/device-setup-alerts.test.ts`, `test/device-setup-transitions.test.ts` and
`test/device-setup-migration.test.ts` from `services/api`. They cover required versus recommended
grants, exact hold/never-hold matrices, parent list/ack/export exclusion, authenticated completion,
protected-alert rollback, poll/scheduler timeout dedupe and paired-device backfill. The live probe
adds G30–G32: a grant-matched tamper is not parent-listed, SOS stays visible, and all-ready telemetry
creates one protected alert with `setupCompletedAt`. From `apps/parent-app`, run
`flutter test test/phone_setup_section_test.dart test/setup_alerts_test.dart`; they prove the server
timestamp, incomplete/protected/repair states, EN/AR body keys, grant labels, ICU plurals, malformed
params and generic lock-screen bodies. These are software gates, not a handset run.

## 2. Prerequisites (dev machine)

| Need | Where it lives here |
|---|---|
| Node + pnpm | this host runs **node 24.19.0** on `PATH` with pnpm 9.0.0 (`packageManager`); CI pins node 24 (`.github/workflows/api.yml`), the same major version as the server image |
| PostgreSQL | Windows service `OSRA-Postgres` (auto-start) or `C:\KARIM\start-pg.bat` |
| Redis | `C:\KARIM\tools\redis\redis-server.exe --port 6379` |
| JDK 17 + Android SDK | `C:\KARIM\tools\jdk-17`, `C:\KARIM\tools\android-sdk` (`ANDROID_HOME` **must** be set, or gradle fails with "SDK location not found") |
| Flutter | `C:\KARIM\tools\flutter\bin` (3.47.1) — **not** on this host's `PATH`: `export PATH="/c/KARIM/tools/flutter/bin:$PATH"` before any `flutter` command |
| .NET SDK | `C:\KARIM\tools\dotnet` (still .NET 8 on 25 Dec 2026; the Windows app needs a .NET 10 SDK since #2210) |
| Python 3.11+ | system python; AI tests need `services/ai-engine/requirements-dev.txt` |

Stack + secrets: the host launcher is `C:\KARIM\familyshield\dist\start-backend.bat` — **outside this
repo** and under a gitignored `dist\`, so a fresh worktree does not contain it. It starts
Postgres/Redis/API and seeds the demo family; the shipped template is
`docs/test-guides/start-backend.example.bat` (fix its `API=` path before using it). The secrets it sets
(`JWT_SECRET`, `INTERNAL_HMAC_SECRET`, `VAULT_KEY`) are required by the probe and e2e; never commit them,
and note that `VAULT_KEY` is **not** the HMAC secret (§3).

```bash
curl -s http://127.0.0.1:3000/health/deep   # {"ok":true,"version":"0.1.0","db":"up","redis":"up"}
                                            # use this, not /health, when apps misbehave: /health
                                            # does not touch dependencies
```

`127.0.0.1`, not `localhost`: on this host `localhost` resolves to `::1` first and a v4-only server then
looks dead (§6, the spare-port trap). The same rule applies to `API_BASE` in §3.

For #1144, run `test/staging-ai-social-route.test.ts`, `test/staging-ai-quota.test.ts`,
`test/stagingQaModel.test.ts` and the AI engine tests. The staged rollout requires security approval.
The existing private Stockholm analyzer endpoint, own-model flags and checkpoint and prompt pins
must be present. Set `OSRA_DEPLOYMENT_SCOPE=staging`, `OSRA_STAGING_QA_ENGINE=own`,
`OSRA_OWN_MODEL_REGION=eu-north-1` and `OSRA_STAGING_AI_ALL_CHILDREN=1` on both the API and
analyzer task. The API also needs the existing analyzer enabled switch and private analyzer URL.
The analyzer needs both the QA analyzer and own-model enabled switches. Keep the private ingress
and current vault configuration. The optional API caps
`OSRA_STAGING_AI_FAMILY_DAILY_CAP` and `OSRA_STAGING_AI_GLOBAL_DAILY_CAP` default to 250 per
family local day and 2,000 per staging UTC day. Invalid cap configuration disables analyzer calls.

During the approved staged window, exercise two opted-in test families and record the live
Stockholm model receipt and Parent result with a harmless control. Confirm missing consent or a
disabled app prevents scoring. Remove `OSRA_STAGING_AI_ALL_CHILDREN` from both tasks to disarm
the broader mode. Mixed versions or mismatched settings use local rules.

## 3. Running the gates

To check the privacy assertions for restore records and account deletion, run
`pnpm --filter @familyshield/api exec vitest run test/restore-record-db.test.ts test/account-deletion-code-2379.test.ts`.
The synthetic controls run without a database. The restore integration cases still require the isolated API test databases and Redis.
A year in a generated UUID or four matching digits in the issued link token must pass. Plant the year in an action detail,
add an unexpected field, or put the phone suffix next to the form and the corresponding check must reject it.

```bash
# from the repo root, once per checkout — CI runs this before its type-check and suite (api.yml)
pnpm --filter @familyshield/api exec prisma generate

cd services/api
export DATABASE_URL=<launcher> INTERNAL_HMAC_SECRET=<launcher> VAULT_KEY=<launcher>
export SITE_NAMES_ENABLED=true  # URL-event e2e rows only; the production default remains off
# Windows launcher alternative: set OSRA_E2E_SITE_NAMES=1 before start-backend.bat.
# Without that opt-in, the launcher leaves SITE_NAMES_ENABLED unset (production default off).
export API_BASE=http://127.0.0.1:3000                  # never localhost — see §6, the ::1 trap

node scripts/e2e.mjs        # 71 passed / 0 failed at 2026-10-21 — the count grows, read the 0
node scripts/qa-probe.mjs   # 151 passed / 0 failed / 0 targets at 2026-10-21 — any failure exits 1
```

The [daily-limit request decision](adr/0049-time-request-resolution.md) route has focused API
coverage in `test/timeRequests.test.ts`. Run it with `pnpm --filter @familyshield/api test
test/timeRequests.test.ts` from the repository root. It checks duplicate submissions, competing
caregivers, rollback if acknowledgement fails, decline, unsupported duration, consent and ordinary
acknowledgement. For a PostgreSQL check, apply the migrations to a fresh disposable database and
decide the same synthetic request concurrently from two allowed caregiver sessions. Expect one
success, one conflict with that success's receipt, one bonus increment and one queued command per
paired device. A device run is separate and must confirm that an approved grant takes effect on the
child device.

`O14`–`O23` are the ADR-0031 MFA-reset group (ten checks, plus a `setup:` check that builds the family
they need; the dated counts above are the last measured run, not a prediction): `O14`
`/mfa/reset/request` refuses a wrong password and an unknown
address with `/login`'s own status and body; `O15` a parent cannot issue `show_reset_code` (`400`, and
nothing queued); `O16` no `show_reset_code` reaches the family before the mailbox link is clicked and
exactly one is sent after; `O17` only the child's own device — never a parent surface — holds the 8-digit
code; `O18` the parent-facing command history shows the row's status and `expiresAt` but never the
plaintext code (the #305 review finding); `O19` a guardian and another family's owner cannot approve;
`O20` `complete` inside the window is `409 window_open` and the factor stays bound; `O21` a
`witness_passed` request cannot be restarted (`409 reset_already_pending`); `O22` a successful `/login`
during the window cancels it (`409 request_cancelled`); `O23` a family with no witness gets
`409 no_witness` with nothing stored (proved by a fourth request after pairing answering `200`, not `429`).

`O24`–`O28` are the two read routes of the ADR-0031 amendment 2026-10-23 (`POST /mfa/reset/status` and
`GET /mfa/reset/pending`), run inside the same `else` block because they need the request it walks:
`O24` `status` writes nothing — two reads leave the request `mailbox_confirmed` with five attempts, the
device command history byte-identical, another parent's session live and `complete` still answering
`409 witness_required` (the DB-level "rows identical" half is the unit test's claim 1, because the probe
has no database connection, §6); `O25` `status` on another parent's valid `requestId` answers
`404 request_not_found`, byte-identical to an unknown id; `O26` `pending` lists the other parent's open
request — never the caller's own, never another family's — with the requester's `displayName` and role;
`O27` a guardian gets `403 role_not_allowed` and an unauthenticated caller `401`; `O28` neither body
carries `codeHash`, `witnessRef`, the plaintext code or the requester's email, and both bodies are
exactly the documented field list. `O25`/`O26` need the co-parent the block now invites, with no second
factor and no request of their own: in `O25` their correct credentials ask about the requester's
request, and in `O26` they are the caller the list is for, while the owner's own open request shows the
caller's request left out. A co-parent with MFA would cost one more `/login`, and the probe already makes
20, which is `/login`'s per-minute limit per address: a 21st aborts a run that finishes inside a minute.
`O16`–`O22` walk the mailbox step through the `confirmToken` that
`/mfa/reset/request` echoes **only** while no email provider is configured and `NODE_ENV` is not
production; on a stack with `RESEND_API_KEY`/`EMAIL_FROM` set they cannot be walked over HTTP and the run
prints one `target` naming them instead of a pass. The seven-day post-window expiry is a database clock
the probe cannot wait for and stays with `test/mfa-reset-expiry.test.ts` and `src/jobs/mfaResetExpiry.ts`.

`VAULT_KEY` is **its own** value, not the HMAC secret: the launcher sets a 44-character base64 key that
differs from the 64-character `INTERNAL_HMAC_SECRET` (measured on this host, 2026-10-18). The earlier
wording here said `VAULT_KEY=<same>`, which supplies the 64-character secret and fails two e2e checks with
`500 ERR_CRYPTO_INVALID_KEYLEN` — the harness trap described under the env table below.

`DATABASE_URL` is what makes `e2e.mjs`'s erasure step count the child's rows in Postgres itself (must be 0
in all 13 tables, ADR-0013) instead of printing a `NOTE` that the count was skipped — that skip is not a
pass. The probe does not need it, and deliberately has no database connection (§6).

### Pairing waits for the parent's Allow (plan 2.7) — probe `G2b`–`G2i`

Since plan 2.7 a pairing code alone gets no device token. `POST /v1/devices/pair/claim` answers `202`
with a claim id and a poll secret; the parent allows the claim (`POST /v1/devices/pair/claims/:id/approve`),
and the phone's next `POST /v1/devices/pair/claims/:id/poll` gets the token (`201`, once). Every script
that pairs a device does all three steps as the parent it already logs in as: `claimApproved()` in
`qa-probe.mjs` and `e2e.mjs`, and `live-api.mjs approve` in the iOS live job, which runs alongside the
simulator and allows only the simulator's own claim. A script that still expects `201` from the claim
itself is out of date.

**When the iOS live job fails on a slow runner (#1749).** `live-api.mjs setup` tries each seeding call
once more on a 503 or no answer, never a third time. `live-api.mjs approve` watches for the claim as long
as the pairing code lives (600 s), keeps watching through a 5xx, a 429 or a dropped connection, writes a
line every 30 s, and names the number of polls and the last answer when it stops. The job prints
`approve.log` however the test step ends, and on failure prints the API log through
`apps/child-ios/scripts/show-live-api-logs.sh api`, which leaves out the claim polls answered 202 so the
cause is not pushed out of view. Rows: `node --test apps/child-ios/scripts/live-api.test.mjs` and
`bash apps/child-ios/scripts/test-show-live-api-logs.sh` (both run in the workflow-lint job). No product
limit is changed for the test.

After a successful poll, `claimApproved()` posts one minimal telemetry report. Since #790 a claimed
device is pending and invisible until its first accepted API request; this setup step is what makes it
visible and witness-eligible. The `G2j` race does the same before reading the device list. The server
writes `pairedAt` after its answer, so `G2j` asks again for up to 5 s while a good answer is empty.
The first list with a device in it decides, and a right one is read once more
(`services/api/scripts/qa-probe-g2j.mjs`); before that wait it failed with `devices=0` in 2 of 6 local runs on 24 Dec. Without the report,
later checks can mistake a legitimately pending device for a missing device or `no_witness`.

| Row | What fails if the guard goes |
|---|---|
| `G2b` | a claim the parent has not allowed gets no token |
| `G2c` | a second claim on a code with a pending one is `409 claim_pending` (the Lua `SET NX`; only a real Redis exercises it) |
| `G2d` | a wrong poll secret gets no token |
| `G2e` | another family's parent can neither see, allow nor deny the claim |
| `G2f`, `G2g` | Deny gives `410` and burns the code |
| `G2h`, `G2i` | nine wrong secrets leave a claim alone; the tenth burns it, wherever the guesses come from |

Before section Q the run sends close to 200 requests in its first minute, so `call()` reads the global
limiter's headers and waits out the window when it is nearly spent, as `qcall` does in Q. A full run takes
about three minutes and reports `rate limit: 0 x 429`.

### The authorization matrix, column by column (plan 2.7) — probe `Q1`–`Q9`

Section Q walks the columns of `docs/QA/security/authz-matrix.md` across every JWT route the API registers (65).
It covers:

- a revoked device (`Q1`) and a revoked parent session (`Q2`);
- an expired token (`Q3`) and a password-reset purpose token (`Q4`);
- no token at all (`Q5`);
- a guardian and a co-parent with no permissions (`Q6`, `Q6b`);
- a device token on the parent-only routes (`Q7`);
- another family's owner (`Q8`);
- outbound email limits (`Q9`, #354): the `familyName` bound, the five-address digest cap, and unconfirmed
  digest addresses left out of send-now. `Q6`/`Q6b` also refuse the digest writes to a co-parent and a guardian.
- after section R, the real `/pair/claim` and `/login` routes keep their own buckets (`S1`, `S2`, #376):
  each is called until it answers 429, and `x-ratelimit-limit` must read 10 and 20. They run last because
  they spend those two buckets for a minute, so a re-run inside that minute stops with exit 2 (wait 60 s).

A failure prints every route that answered wrong, as `METHOD path -> status error`, so read the detail, not
the count. Things to know when running it:

- **It needs `JWT_SECRET`** in the probe's environment for `Q3` and `Q4` (they mint tokens). Without it they
  report `target`, the same as G18.
- **It takes about 3 minutes, and that's expected.** The section makes about 430 requests and paces itself on
  the limiter's `x-ratelimit-remaining`/`x-ratelimit-reset` headers. The global limit is 200 a minute per
  address (`GLOBAL_RATE_LIMIT`, `src/lib/rateLimits.ts`), so it waits for the window instead of tripping the probe's 429 abort. Don't
  remove the pacing to make it faster. The probe would then abort on the limiter, not fail.
- **It covers what unit tests can't.** The unit harness (`buildApp`, `test/helpers.ts:115`) has no global
  `preHandler`, so revoked devices and revoked sessions are only ever tested here, against a live server.
- **Mutants measured** (six guards removed at once; each Q check named its route): see the matrix, §1a.

### The digest confirmation page, as a browser sends it (#354) — probe `R1`–`R6`

The confirmation link is the one route a stranger reaches, from a mail client, with no session. On #354
its button answered **415** on every press, because Fastify has no parser for the form's
`application/x-www-form-urlencoded` body, and the unit test missed it by posting with no content type.
Section R sends what a browser sends:

- the mailed link's GET is a page whose buttons post the token back, with `cache-control: no-store` (`R1`);
- the button's form POST (empty body, token in the URL) reaches the handler (`R2`), and a malformed token
  gets the 400 page (`R3`);
- a JSON caller still gets JSON (`R4`);
- no other route reads form bodies (`R5`, a form POST to `/v1/family/children` stays 415);
- the form body is bounded at 1 KB (`R6`, 4 KB is 413).

The probe has no mailbox and no database connection (§6), so it never holds a live token. A well-formed
unknown token goes through the same parser and handler, so `R2` expects the **404 page**. The confirmed
case, and the second press of a used link, stay unit tests in `test/digests-abuse.test.ts`.

Section R runs straight after Q, which leaves the limiter nearly spent on purpose. So R paces on the same
`x-ratelimit-*` headers and waits out one window on a 429, and only a second 429 aborts. Measured with the
window spent beforehand: one 429, a 37-second wait, then the expected 404.

**Mutants measured** against a live API, one at a time, 2026-10-24:

- delete the `addContentTypeParser` call in `routes/digests.ts`, and `R2` fails;
- register that parser in `server.ts` instead, and `R5` fails;
- drop `no-store` from the GET page, and `R1` fails;
- raise its `bodyLimit` to 1 MB, and `R6` fails.

### The device push-token route (#319) — probe `P1`–`P3`, `N6d`

`POST /v1/devices/:id/push-token` is the child agent's own registration path, and device-only by
decision (Claude, 2026-10-23): `requireFamily` keeps the family scoping, a role gate refuses every
parent (`403 device_role_required` — the same refusal `GET /:id/commands` sends), and
`requireOwnDevice` confines a device token to its own id, so a sibling device in the same family is
refused `403 forbidden`. The preHandler order matters: `requireOwnDevice()` deliberately lets parent
tokens through, so it is not the gate that keeps parents out. The body is `{ token }`, 20–4096
characters, the same field `POST /v1/me/push-token` reads, and the answer is `204` with no body. The
same token is cleared from every other device row in the same transaction ("one token, one device"),
so a phone unpaired and paired again — possibly into another family — cannot keep its old row waking
it.

**The parent capability was removed, not deprecated.** A parent with the `devices` permission used to
set a child's token (audit finding 6 / #124); it had no legitimate caller. Do not "restore" it: an
edit that adds `requireParent` back, or that drops the role gate as redundant, is the regression these
checks exist for.

The probe pins four: `P1` the device registers its own token (`204`, no body), `P2` the same device
token used against another device id is `403 forbidden`, `P3` a parent token is
`403 device_role_required`, and `N6d` both a co-parent and the owner are refused the same way — the
stronger replacement for #124's "co-parent without the permission" assertion. `N6e` (an owner's
`200` returning a sanitized device) is retired with the behaviour; both retirements are acknowledged
in `scripts/probe-gate-acks.json` with their reasons. `test/devices.test.ts` pins the same shape
against mocks — own-204, sibling-403, parent-403 (with and without the permission), the
one-token-one-device outcome, and `400` for a 19-character token and for the old `{ pushToken }`
body. Stated mutants: removing `requireOwnDevice()` turns the sibling case into a `204`; dropping the
role gate lets a parent write (`204`); dropping the `updateMany` leaves the old row holding the token.

### The AI evaluation harness (plan 4.2/4.3) — no stack, no key, seconds to run

```bash
cd services/ai-engine
export PYTHONIOENCODING=utf-8          # Windows consoles are cp1252 and raise on Arabic stdout
python -m pytest tests -q              # 54 passed at 2026-10-21 (20 before this harness existed)
python -m eval.banks                   # validate every template bank; must print the 7-row table
python -m eval.generate --check        # fail if eval/dataset.jsonl is stale against the banks
python -m eval.run_eval --scorer regex # publish-grade table; --write-md EVAL.md refreshes EVAL.md
python -m eval.run_eval --split test   # the held-out half of the template split (not yet run)
python -m eval.run_eval --scorer deepseek --limit-per-category 5   # plan 4.1, needs DEEPSEEK_API_KEY
```

Six things to know before reading a failure:

- **`--scorer deepseek`** is plan 4.1 and lives in `eval/deepseek_scorer.py`, evaluation only: the key comes from `DEEPSEEK_API_KEY`, results are cached by `(model, text)` in a gitignored file, and it is never imported by `model.py`. A missing key is one line, not a traceback. In CI it runs from `.github/workflows/ai-eval-deepseek.yml` on `workflow_dispatch` only — GitHub refuses to dispatch a workflow that is not on the default branch.
- **`--scorer regex` measures the rules layer alone** (`eval/run_eval.py:score_regex`), which is what
  runs when no checkpoint is shipped. `--scorer model` uses `MODEL_PATH`; `--scorer deepseek` refuses
  to run by design until plan 4.1 exists and the key is a repository secret.
- **A low recall is a published result, not a red gate.** Arabic is 0.00 across all seven categories
  (`EVAL.md` §The headline): the rules are English regular expressions, so nothing can match. CI runs
  the harness without a recall floor for exactly this reason — a floor of 0 cannot fail.
- **`test_regex_floor_catches_its_own_vocabulary` is the control.** It keeps the published numbers
  honest: the banks use paraphrase, so if that test fails the scorer itself broke, and if
  `test_regex_floor_is_blind_to_arabic` fails someone added Arabic rules and `EVAL.md` must be
  regenerated before the old numbers are quoted again.
- **The dataset is generated, not edited.** Change a bank, then `python -m eval.generate`, then commit
  the regenerated `dataset.jsonl` in the same change; a hand-edited row is a row the seed cannot
  reproduce. `eval/schema.md` carries the row format and the rule for adding a public or
  parent-reported source.
- **The split is per pattern, not per row.** A pattern is a template, its translation, its gender twin and
  a retelling of it (in another person, or with one detail changed) under one id, so none of them can sit on the other side of the
  split. `--split {all,dev,test}` filters before scoring; `all` is the published table, and `test` is held
  out from tuning — not from the prompt's author, who wrote every template (`EVAL.md` §The dev/test
  split). A row whose `provenance.split` has drifted from `eval/split.py::split_of(bank, pattern)` fails
  `test_committed_dataset_agrees_with_the_split_rule` — regenerate the dataset rather than editing it.

### Staging synthetic Bedrock endpoint (plan 4.1, #962)

Run `python -m pytest -q tests/test_staging_qa.py` from `services/ai-engine` to check the
analyzer's Frankfurt HTTPS endpoint validation and the existing fixture and expiry gates. The
environment Terraform tests check that only the armed analyzer receives the endpoint's regional
URL and that its invocation grant is restricted to that endpoint and model.

Use a separately reviewed staging plan for live verification. From the analyzer subnets, confirm
that the regional hostname resolves to the approved endpoint interfaces and that TLS hostname
verification succeeds. Record pass or fail without logging addresses. Use only the approved
synthetic fixtures for inference. Capture one successful trace and evidence that unapproved or
expired requests are rejected. The `/health` response measures process liveness.

For the optional provider comparison, run `pnpm exec vitest run test/social.test.ts
test/stagingProviderOutcomes.test.ts test/stagingQaModel.test.ts test/alerts.test.ts` from
`services/api`. On the approved synthetic staging pair, an explicitly set `OSRA_STAGING_QA_ENGINE`
(`bedrock`, `own` or `both`) requests attributed outcomes from the private analyzer. With the variable
unset the API uses the existing Bedrock response. All pairing, consent, source and expiry checks apply
before the call.

Each selected scan adds a `StagingScanOutcome` row. It holds the trace, child, optional vault event,
time, provider result class, model version and the score of each category the provider explicitly
flagged. A timed-out peer and a completed benign peer can be distinguished in that row. The existing
family-scoped alerts response carries explicitly positive providers in `metadata.providerOutcomes`.
The alert retains the usual per-child and per-app throttle. Include the receipt table in the approved
staging wipe. Child erasure also removes receipts for that child.

### Notification env (Phase 2a) — all optional

| Variable | Effect when set |
|---|---|
| `FCM_SERVICE_ACCOUNT_JSON` (JSON or base64) or `FCM_SERVICE_ACCOUNT_FILE` | Enables parent push via FCM HTTP v1 (Android, web, and iOS through Firebase). |
| `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID`, `APNS_ENV` | Enables direct APNs for native iOS tokens. `APNS_BUNDLE_ID` is the parent app (alert pushes). |
| `APNS_DEVICE_BUNDLE_ID` | The iOS child agent's bundle id, the topic of the silent device wake and the visible ring alert (5.5 PR D, #750). Unset, neither is sent: under the parent topic Apple would refuse them with `DeviceTokenNotForTopic` and the token would be cleared as dead. Non-ring wakes go as `apns-push-type: background`, priority 5; an iPhone `ring` is the one child alert push (`alert`, priority 10, time-sensitive, mutable content, `osra-ring` collapse, bundled loc-keys only). |
| `PUSH_MIN_SEVERITY` (`info`\|`warning`\|`critical`, default `info`) | Severity floor; SOS and tamper always push. |
| `RESEND_API_KEY`, `EMAIL_FROM` | Enables real email. Without them emails are logged (dev) or a warning is logged (production); invites then echo `acceptToken` in dev only. |
| `SIGNUP_ALLOWED_SHA256` | Who may create an account: SHA-256 digests of the allowed addresses (trimmed, lower case), separated by commas, or `open`. Not set = open (staging, CI, development); production refuses to deploy without it. An address that is not listed gets `403 signup_closed`, also when it already has an account. Signing in is not affected. |
| `APP_PUBLIC_URL` | Base URL used in reset/invite/digest links (default `http://localhost:3000`). |
| `DIGEST_HOUR` (default 18, the family's **local** hour per `Family.timezone`), `JOBS_ENABLED` (`0` disables the in-process scheduler) | Digest delivery schedule (ADR-0017). `DIGEST_HOUR_UTC` is the pre-ADR-0017 name: still read as a **local** hour, deprecated, and logged at boot when it is the one set. The e2e/probe stacks should set `JOBS_ENABLED=0`. |
| `ROLLUP_HOUR_UTC` (default 2), `RETENTION_DAYS` (default 90, floor 7), `LOCATION_RETENTION_DAYS` (default 30, floor 7, never above `RETENTION_DAYS`; ADR-0028 decision 5), `ROLLUP_RETENTION_DAYS` (default 365), `ALERT_RETENTION_DAYS` (default 365, may be lowered but **never raised past 365**; Play decision 10 B) | Phase 2c nightly usage rollup + retention (ADR-0013); same `JOBS_ENABLED` switch. `LocationPing` rows are deleted at the location window, every other raw table at `RETENTION_DAYS`. External cron: call `runUsageRollup()` from `src/jobs/usageRollup.ts`. |
| `DEVICE_SILENT_MINUTES` (default 30, safe minimum 30 = 2 × the agent's 15-minute telemetry cadence), `DEVICE_SILENT_ALLOW_TIGHT` (test only) | Device-silence watch (plan 1.9 finding): an `online` device unseen for longer raises one `tamper` / `device_silent` alert and is set `offline`; 5-min tick, Redis claim per episode; same `JOBS_ENABLED` switch. External cron: `runDeviceSilenceCheck()` from `src/jobs/deviceSilence.ts`. **Corrected 2026-10-18 (audit finding 4):** the job matched `active`, a status no writer produces, so it never fired; it matches `online` now and `test/device-silence.test.ts` drives a real telemetry POST into the job. **Since #166 the window is validated against the cadence:** `WorkScheduler.kt:48` reports telemetry every 15 minutes and `LocationService.kt:430` pings every 5 while stationary, so a value below 30 (two telemetry intervals) is raised to 30 at boot with a warning naming the cadence; the 5-minute floor survives only under `DEVICE_SILENT_ALLOW_TIGHT=1`, which logs a `TEST ONLY` warning and exists for the TR-22 hardware row. A unit test reads both Kotlin constants, so changing either cadence fails the API suite. |
| `INTERNAL_SIGNING_ALLOW_V1` (default **off** since 2026-10-17; `1` opts in), `INTERNAL_SERVICE_CALLERS` (default `ai-engine`) | ADR-0014 signing v2: legacy body-only signatures are refused (`401 legacy_signature_disabled`, probe check J7) unless the operator sets `1` for a rollout whose agents still sign v1 — the probe then reports target J7 so the state is visible; the global secret works only as a named service caller. Agents' clocks must be within 5 minutes of the server's or every signed call is `401 stale_timestamp`. |

Running `e2e.mjs` and `qa-probe.mjs` back-to-back within one minute from one host trips the API's
200 req/min rate limit. Since #112 and #126 the later gate stops with
`ABORT: rate limited by the API (n x 429) - wait 60 s and re-run` and exit **2** instead of recording
the throttled calls as failures — wait 60 s and re-run it alone; it is the limiter, not the product.

`VAULT_KEY` must be a base64-encoded 32-byte key (e.g. `head -c 32 /dev/urandom | base64`); any other
length makes `/v1/social/scan` return 500 `ERR_CRYPTO_INVALID_KEYLEN` and fails two e2e checks — a
harness trap, not a product bug.


**Family invitations in the live probe (N4–N7).** Use disposable families on the isolated test stack
with its email verification fixture enabled. N4a checks that an owner who still has a child cannot leave
that family by accepting an invitation. It checks the refusal and reads the family and child back.
A separate verified owner with an empty family accepts a fresh invitation. N5 checks the destination
family, then N6 and N7 check that the new co-parent can use only the granted permissions. A refusal alone
cannot establish that those permission checks ran.

**Reading the probe output.** It prints three severities, deliberately:

- **failures** — an invariant is broken. The gate exits non-zero; fix it before merging.
- **targets** — behaviour that needs a product decision before it can be asserted (replay protection `J2`,
  the global-secret fallback `J6`; consent revocation `J3 (+ J3b processing stop, J3c safe-direction, J3d agent commands)` is now resolved and enforced as a gate check). Non-gating, so the gate stays actionable; do **not**
  turn a target into a silent pass.
- **notes** — observations for the record (e.g. a route a parent can call that drains a device queue).

Rule: never make a check pass by loosening it. If a check is wrong, bring the evidence and fix the check
explicitly, in its own commit, with the reasoning in the PR.

### Device hostname without WAF (#1398, roadmap 5.8b)

Plan checks (CI `terraform validate`, `infra/terraform/env/tests/environments.tftest.hcl`): with
`device_hostname_enabled` off nothing changes; with it on, the device ALB has no web ACL, its HTTPS listener
answers 404 by default, each of the five forward rules carries a path and a method condition with at most five
values, no rule forwards sign-in, pairing, parent controls, account, billing or command acks, rules and
blocklists are GET only, and the API tasks serve both target groups. API: `test/rate-limit-device-key-1398.test.ts`
(a verified device token gets its own bucket, forged tokens stay on the address bucket) and
`test/device-host-header-1398.test.ts`. Android: `DeviceHostInterceptorTest` (only `devices.<current host>` is
accepted; ack, history and `PUT` rules stay on the main host; network error or load-balancer 404 falls back and
skips the device host for 10 minutes).

**Staging acceptance**, after the apply with `device_hostname_enabled = true` (and `waf_enabled = true`):
`curl -s -o /dev/null -w '%{http_code}' https://devices.api.staging.osratech.com/v1/auth/login -X POST` answers
`404`; `GET /v1/devices/<id>/commands` without a token answers `401`; any API response carries
`X-OSRA-Device-Host`; after a Flip4 build with this change runs 15 minutes, the WAF's `AllowedRequests`
metric covers only the parent and sign-in traffic while the device ALB's `RequestCount` carries the check-ins.

### The idle-request budget (roadmap 5.8) — `P4`–`P6`

`P4` asserts the agent cannot read its own request accounting (`403`) and `P5` asserts that the parent's view
carries counts only: the window is named, and no route key contains an identifier. `P6` is the measurement
itself — with `IDLE_BUDGET_M10` **unset** it prints the busiest 10-minute window as a `target`, and with the
variable set to a number it becomes a gating `check`. It stays unset until the rate is measured on the Flip4;
a threshold invented in code is a gate measuring the author's guess, which is the failure this row exists to
stop. Read the number from `GET /v1/devices/:id/requests` (`busiestWindow.count`) — the busiest window, not
an average, because the acceptance is a claim about the worst ten minutes.

**The API has to be counting for that number to mean anything.** Counting is enabled with
`IDLE_BUDGET_COUNTING=1` and is **off by default**: the harness sets it (`services/api/vitest.config.ts`) and
so does staging (`infra/terraform/env/ecs.tf`, `environment == "staging"`), while production leaves it unset
because a per-device hash does not deserve the cache node that carries flags and durable revocation. With it
off, the read route still answers but returns `counting: false` and `withinBudget: null`, and `P6` is a
`target` that says counting is disabled — a busiest window of `0` there would mean "nothing was written", not
"the phone stayed idle". Start the API under test with the flag before running a measurement.

### Request-log sampling (#1397, roadmap 5.8a)

`services/api/test/request-log-1397.test.ts` pins the rules: one `request completed` line per kept request and
no `incoming request` line; every status >= 400, every request >= 1 s and every route outside
`ROUTINE_DEVICE_ROUTES` (`services/api/src/lib/requestLog.ts`: parent actions, sign-in, pairing, command acks)
is always logged; successful routine device check-ins are logged with probability `LOG_SAMPLE_DEVICE_OK`
(default `0.05`, clamped to 0..1, `sampled: true` on the line); and a handler that logs a whole body leaks no
location, message text, name, email or token (pino `redact`, `[redacted]`). Run it with
`pnpm --filter @familyshield/api exec vitest run test/request-log-1397.test.ts`.

**On staging, read the logs knowing the sampling.** A missing line for a successful command poll, telemetry,
activity, location ping, social scan or rules/blocklist read is expected; a missing line for an error, a slow
call or a parent action is a bug. To see every check-in while debugging one phone, set `LOG_SAMPLE_DEVICE_OK=1`
on the task and redeploy; set it back afterwards. Acceptance on staging: in a 15-minute window, error and
parent-action lines all present, routine device OK lines about 5% of those calls (compare with the ALB
request count), and no family data in a CloudWatch Logs Insights search for `lat`, `lng`, `email`, `token`.


## 4. CI (GitHub Actions)

**Review signatures (#2574).** Run `node scripts/check-verified-gate-signers.mjs --selftest` with
`jq` installed, then `node scripts/full-test-gate.mjs --selftest`. Both checks use GitHub's
`performed_via_github_app.slug` on each comment. When it is `claude`, a signature as Codex,
Kimi-Mac, K31, Antigravity, Neon or Hydrogen cannot count. Ahmed still signs from his own
account. A missing app field leaves the existing account and signer checks in force.
A footer in the comment has no say in the app check.

The app field cannot tell two Claude threads apart. Before a build leaves the team, compare each
required Bureau review against that Bureau's own pull request number and head list. A missing entry
needs the Bureau's review even if CI is green.

| Workflow | Runs on | Purpose |
|---|---|---|
| `ci.yml` | every PR | **`probe-integrity`** (`scripts/check-probe-integrity.mjs`, PRs only — the probe's assertion set may only be extended; its `--selftest` runs in `workflow-lint.yml`). Until 2026-10-24 this file also held the five build-and-test jobs below |
| `api.yml` | `services/api/**`, `packages/**`, the root `package.json` / `pnpm-lock.yaml` / `pnpm-workspace.yaml` / `turbo.json`, the two agent files `device-silence.test.ts` reads (`WorkScheduler.kt`, `LocationService.kt`), those `paused-devices-db.test.ts` reads (`TamperAlertWorker.kt`, `UninstallAlertNotifier.kt`, `apps/agent-desktop/Services/**`), and `IdleCadence.kt`, which `poll-cadence.test.ts` reads (#353) | Builds the shared packages, generates Prisma, builds the API (the type-check) and runs its vitest suite |
| `parent-app.yml` | `apps/parent-app/**` and `services/api/src/routes/alerts.ts` (the alert-category parity test reads it, #344) | On `ubuntu-latest`: `flutter analyze`, `flutter test`, release AAB build and its manifest check, plus a debug test APK whose signer is checked against the public CI-test fingerprint on `main`. On `macos-14`: `flutter build ios --release --no-codesign` and two assertions on the committed iOS tree (bundle id, `Info.plist` display name + locales), but on a PR or a push only when it changes `apps/parent-app/ios/**`, `pubspec.yaml`, `pubspec.lock` or this workflow; weekly and by hand always — see the iOS section below |
| `child-android.yml` | `apps/child-android/**` and `scripts/check-merged-manifest-gate.mjs` | `testPlayDebugUnitTest` + `testFullDebugUnitTest`, `assemblePlayDebug` + `assembleFullDebug` + `assemblePlayRelease` + `assembleFullRelease`, the merged-manifest gate, and both release APKs' `targetSdk` and the cleartext configs, each failing the job (#361); both debug APKs must carry the expected CI-test signer on `main`; the two labelled debug APKs are kept 14 days. The ordinary child job's synthetic staging proof never re-signs or publishes. A separate `publish-staging` job runs only on `main` after `child-android`, holds `contents: write` only there, builds with real `CHILD_GOOGLE_SERVICES_JSON_B64`, verifies the CI-test signer on the exact output APK, and publishes that APK plus detached-signed `latest.json`; production `fullRelease` is unchanged |

For the staging update contract, run `node --test scripts/check-staging-update-manifest.mjs` and
`node --test scripts/check-ci-test-signing.mjs`. The tests generate only throwaway Ed25519 material, verify the
exact manifest bytes and signature, reject foreign packages/hosts/explicit ports, confine release-write permission
to the separate main-only job, and prove that a failed APK upload prevents manifest upload. The workflow records
the final APK SHA-256 and passes it as `--expected-sha256`; publication refuses a missing/mismatched digest or a
detached signature that does not match `OSRA_FULL_UPDATE_STAGING_KEY` before any release call. The output path is
set through `GITHUB_ENV`, not the unavailable job-level `runner.temp` expression context.
`scripts/staging-update-manifest.mjs` requires the named CI-test key for signing and the built-in `GITHUB_TOKEN`
only for publication on `refs/heads/main`; local contract tests never create a release or use real key material. |
| `agent-desktop.yml` | `apps/agent-desktop/**` | Debug and Release `dotnet test`, co-located self-contained win-x64 service/tray publishes and the unsigned `OSRA.Windows-W1-unsigned` artifact, on a Windows runner (billed above the Linux rate, about 1.67× at the 2026 rates). A second job, `web-filter`, runs `run-windows-web-filter.ps1` and `run-windows-tray.ps1`, each on a machine of its own. `windows-11` runs the unit tests, the pipe check, the installer rows, the web filter rows and the tray rows on GitHub's Windows 11 (`windows-11-arm`), once with the win-arm64 and once with the win-x64 package. That machine has an Arm processor, so win-x64 runs there through Windows' own translation. `oldest-windows` runs the installer, web filter and tray rows on `windows-2022`, the oldest Windows GitHub offers, whose registry says Windows 10 meanwhile. It is a hint for Windows 10, not a check of it (#2287) |
| `ai-engine.yml` | `services/ai-engine/**` | `pytest`, then the evaluation banks, the generated-set check and the regex-scorer evaluation |
| `ios-ci.yml` | six path patterns: `apps/child-ios/**`, `apps/parent-app/ios/**`, the workflow itself, and the three API contract files (`services/api/src/routes/devices.ts`, `services/api/src/routes/alerts.ts`, `services/api/src/lib/internalAuth.ts`); `push` runs on `main` only, plus weekly Monday 01:23 and `workflow_dispatch` | The **child** agent's iOS gate (SwiftPM build + `generic/platform=iOS Simulator`). Since 2026-10-24 it is no longer the only iOS gate: the parent app's Flutter iOS build is the `parent-app-ios` job in `parent-app.yml` |
| `api-image.yml` | PRs touching what the image is built from: `services/api/**`, `packages/**`, the root package files, `.dockerignore` | Builds `services/api/Dockerfile` from the repo root (`docker/build-push-action`, `push: false`, `linux/arm64` on GitHub's arm64 runner) and runs `services/api/scripts/verify-image.sh` inside the result, then migrates, seeds twice and boots the image against Postgres and Redis. `verify-image.sh` also checks that the single `eu-central-1` RDS root CA is at `/app/certs/rds-eu-central-1-rsa2048-g1.pem` (exactly one certificate, readable and not writable by the API's user, #919), that with `DATABASE_TLS_VERIFY=required` the image refuses to boot on an unverified database URL or on a multi-certificate `sslcert` bundle (`/app/certs/rds-global-bundle.pem`) without printing the URL (#766 item 3, #919), and runs `scripts/check-db-tls.mjs` inside the `linux/arm64` image against a local TLS PostgreSQL wire server to prove right-first 2-cert bundles connect while wrong-first 2-cert bundles are refused on OpenSSL (#924 review). The Dockerfile has no `|| true`, so a failed install or build fails the PR, and a build that cannot migrate or seed fails it too. ECR stores images rather than building them; publishing needs an OIDC role scoped to the one repository (#258) |
| `workflow-lint.yml` | every PR | `scripts/check-workflows.mjs --strict` — a YAML file GitHub rejects means **zero jobs run**, so this is checked in its own file — and `scripts/check-docs-links.mjs` in the same job, with the self-tests of the other gates. Among them `scripts/check-verified-gate-signers.mjs` (2026-10-23): it fails if `verified-gate.yml` could read a verification from any account but the agent account, structurally and by running the gate's own jq filter over fixture comments (`--selftest` proves both layers fail on the pre-fix filter; without `jq` it runs the structural layer only, and in CI a missing `jq` is exit 2). Since 2026-10-24 also `scripts/check-ci-paths.mjs` (below) and `scripts/verified-gate-carry.mjs --selftest` (below). Since 2026-11-13 also `scripts/check-ci-cost-guardrails.mjs` (below). Since 2026-11-12 also `scripts/check-site-design.mjs` (roadmap 3.19): `site/style.css` must carry the values of `docs/design/tokens.json` under the same names in both themes, no colour outside those two blocks, nothing loaded from another site, `dir="rtl"` on an Arabic page and no physical side in the sheet; rules and fixtures in `docs/design/WEBSITE.md` §5. Since 2026-11-12 also `scripts/check-user-visible-brand.mjs` (issue #608): fails any tracked or untracked repo file carrying the pre-OSRA user-visible forms, with exact-path exemptions for the dated QA audit records and only the two named legacy demo-email migration constants; rules, fixtures and CLI wiring in `--selftest` |
| `verified-gate.yml` | On every PR to `main`: `state:verified` **and** a `Verified-sha:` line at the head, in a comment written by the agent account `handfulofluck-lab` and signed by a verifier (`AGENTS.md` §6.4, §6.5 rule 6). A comment by any other account is never read: the run log prints how many were left out. Since 2026-10-24 the carry-forward decision is `scripts/verified-gate-carry.mjs <signed-sha> <head-sha>`, run from `origin/main` so a PR's edit to the script does not judge its own carry-forward (the workflow file still comes from the PR; see #359). It exits 0 when only clean merges of main followed the signature and the PR's own `-U0` patch is unchanged; 1 when that patch moved, or when a merge after the signature was not a clean merge of its parents (a conflict, a resolution, an evil merge, or a merge with other than two parents); 2 when it cannot decide (missing or unknown sha, not an ancestor, a non-merge commit after the signature, git older than 2.38 so a merge cannot be re-run). Context is ignored, so position is not compared — a line moved by a hand-edited merge is refused by the clean-merge rule, and the only remaining limit is a line moved by a clean merge, which is git's own result. `--selftest` runs seven cases on real git repositories. Local: `node scripts/check-verified-gate-signers.mjs --selftest` and `node scripts/verified-gate-carry.mjs --selftest`. Since 2026-10-31 the trigger list also carries **`edited`**: when a stacked PR's base branch is deleted GitHub retargets the PR to `main` and announces it only as `edited` (`changes.base`), so without that event the required check is never created at all and the PR cannot merge while every visible check is green (#501; measured on the scratch PR #503 — see §6) |
| `full-tests-report.yml` | When `verified-gate`, iOS CI, Child Android, Agent desktop or Parent app ends | `scripts/full-test-gate.mjs` posts the check `full-tests` (osra#2100): green when the results of the four long workflows allow a merge of this head, red when not, unfinished while waiting. It stops a merge only once `main`'s protection asks for it. Right before merging run `--merge <number> --head <commit>`: exit 0 means it may be merged now. Keep auto-merge off with an exception. If GitHub includes the report itself in a workflow’s jobs, the gate checks its identity against the Checks API before excluding it. Run the self-test to check both the previous red report and a genuine failed job with the same name (#2485). Asking less of the tests than `main` is red by itself. Exceptions: `scripts/full-test-exceptions.mjs`. Rules are in the script's header, required jobs in `scripts/full-test-jobs.json`. Local: `--selftest`, `--check`, `--pr <number>`, and `--pr <number> --base <commit>` to look back at a merged one |
| `daily-full-tests.yml` | Every night at 02:07 UAE, and by hand (says only what it would start, unless `dry_run` is off) | Starts the full iOS CI, Child Android, Agent desktop and Parent app runs for each open pull request whose newest head had only the **quick checks**. On an ordinary push these four compile or analyze only. They run in full on `main`, weekly, by hand (`gh workflow run <file> --ref <branch>`), for forks, and when a change touches more than ordinary source, test and text files: `scripts/full-or-short.mjs` lists what is ordinary, and everything else is full. A short run never counts for a merge. **Before asking for a signature on Lock, SOS, blocking or sign-in, start the full run yourself** |
| `terraform.yml` | On a PR touching `infra/terraform/**`: `terraform fmt -check -recursive` plus `init -backend=false` and `validate` in `base/` and `env/` (Terraform 1.13.4, no credentials, no `plan`). `plan` and `apply` stay human steps — see `infra/terraform/README.md` |

| `main-guard.yml` | Detects a commit on `main` that did not arrive through a pull request |

The API image check runs `node dist/scripts/run-training-batch.js --help` from
`/app/services/api` with networking disabled. The command must print usage and
exit successfully without creating a training batch.

For #1418, `child-android-apks` contains only server-labelled debug APKs:
`osra-child-<run>-play-debug-no-built-in-server.apk` and the corresponding Full filename. The parent debug
artifact is `osra-parent-<run>-debug-no-built-in-server.apk`. Each job summary lists the artifact and its
server selection. Production release APKs are still built and checked, but are not tester artifacts before
production is live; the store AAB and its signing checks are unchanged. See `docs/test-guides/CI-SECRETS.md`
for the protected signer and the separate staging-publication decision.

The verified-gate policy self-test checks Neon’s `neon/` author prefix and `— Neon` ordinary signature.
It covers both directions of the cross-family restriction with Antigravity and Hydrogen, preserves their
existing cross-family pairing, and checks that Neon cannot supply an R3 security key. The signer-fixture
check accepts Neon’s signature from the shared agent account and rejects it from other accounts.

The verified-gate policy self-test also checks Kimi-Mac’s `kimimac/` (and `kimi-mac/`) author prefixes and
`— Kimi-Mac` ordinary signature. It verifies the same-family restriction with K31/K31-Mac (DeepSeek;
Kimi-Mac moved to DeepSeek 4.1 Flash, maintainer 2026-11-27 12:42 UAE) and the cross-family pairing with
Kimi Code (Moonshot), and confirms Kimi-Mac cannot supply an R3 security key. The signer-fixture check
accepts Kimi-Mac’s signature from the shared agent account and rejects it from other accounts.

The Mac phase1 tooling has a fake-only suite beside the org-audit tests:
`python3 -B -m unittest discover -s infra/terraform/org-audit/tests -p 'test_agent*.py'`.
The CI setup disables the Terraform output wrapper: isolated test environments intentionally omit
its binary-location variable. The native binary preserves exit codes without wrapper dependencies.
Terraform must be on PATH for provider-free evaluation of actual HCL. No AWS credentials, profile,
network session, credential file or login-Keychain access is used. The CI job also runs plan-only mock
AWS/archive providers; mock results are not an AWS IAM simulator or permission proof.

The suite checks credential-process boundaries, early refusal of both Mac rotation entry points,
the complete original watcher-deny list (including unconditional key creation), stricter key guards, explicit metadata actions, scoped account/region/role targets and separate
user/SourceIdentity ceilings. Content reads and IAM writes must be denied even when another policy
would allow them. The expiry fakes cover all current keys, pagination, equality at the fixed deadline,
renewal, missing/malformed tags, concurrent key deletion and sanitized status/count diagnostics.
Literal-date tests cover just before/equality/after and require reconciliation with the protected tag.

Each regression names its mutant: an administrator or wildcard-read grant, changed role target,
missing SourceIdentity guard, premature key deletion, first-key-only expiry, or changed equality
cutoff must turn the relevant test red. Existing audit-deny lists and conditions remain pinned.
Separately approved private checks must establish the real mapping, trusts, boundaries, permission
results, runtime identity, fixed deadline and delivered alarms. These local tests do not authorize
access or establish live readiness.

The scenario helper's own gates (#668) sit in those two workflows rather than a third: **`workflow-lint`**
runs `node --test scripts/hardware/scenario-family.test.mjs` and asserts both `pass 21` and `fail 0`, so a
skipped or empty run cannot be green by silence, and **`api-image`** runs the live `create` → `delete` case
against the booted API with `SCENARIO_API_BASE=http://127.0.0.1:3000`, its `paths:` naming both helper files.
The live case's counter-assertion is the `psql` before/after: every table's row count and the family id set
must be identical, which is what proves the erasure rather than trusting the routes' 404s.

Local equivalents of the two lint gates (the workflow lint is also installed as a pre-push hook by
`scripts/install-git-hooks.sh`):

```bash
node scripts/check-workflows.mjs --strict
node scripts/check-docs-links.mjs          # 0 broken links — the only gate a docs-only PR must pass,
                                           # and the pre-push hook refuses a push that breaks one
node scripts/check-docs-links.mjs --selftest   # the gate's own fixtures (#324)
node scripts/check-user-visible-brand.mjs          # no old user-visible branding (issue #608)
node scripts/check-user-visible-brand.mjs --selftest  # 60 cases: each rule fires, and the CLI wires it
node scripts/check-redis-durability.mjs        # ElastiCache must not be able to lose revocation state
node scripts/check-redis-durability.mjs --selftest   # 6 cases, one per rule and per way to fake it
node scripts/check-production-taskdef.mjs --selftest  # 71 checks: a release task definition, one fixture per rule (gate #637)
node scripts/check-production-taskdef.mjs --source    # every variable the API reads is required, allowed or forbidden in production
```

**The production task definition check (gate #637, box 3).** CI runs only `--selftest` and `--source`: they prove
the rules fire and that every variable the API reads (dotted, destructured, or `env[CONSTANT]`) is classified. The
evidence for the gate is a third run, on what AWS holds. Claude (server gate) runs it from the maintainer's PC with
the production profile, once per candidate build, and again after any change to the task definition:

```bash
aws ecs describe-task-definition --task-definition osra-production-api --region eu-central-1 > taskdef.json
node scripts/check-production-taskdef.mjs --file taskdef.json --account <production account number>   # add --pre-launch before the store credentials exist
```

The whole output (it names variables and never prints a value) is posted on #637 as "Row 3 evidence", with the task
definition revision and the image tag. `taskdef.json` is not committed and not posted. A finding is fixed in
Terraform, never by editing the file. What the check refuses besides switches and misplaced secrets: a setting held
as a `secrets` entry (its value cannot be read, so it was not checked), `environmentFiles`, any volume or mount
point, a task role, an image, secret or execution role in another account, added Linux capabilities, a
non-essential container, and `TRUST_PROXY` other than `1`.

**The user-visible brand gate (issue #608).** `scripts/check-user-visible-brand.mjs` fails on any
tracked or untracked-but-not-ignored repo file carrying the pre-OSRA user-visible surfaces — the old
export filename, the old support domain/email, the desktop data folder named as a path segment or
path string, and the Windows test-certificate subject — while allowing the internal identifiers
(`FamilyShield.Agent.*`, `com.familyshield.agent`, the `X-FamilyShield-Signature` header) and the
one-time migration's reference to the legacy folder. The dated QA records are exempt by exact path —
`docs/QA/KCL-2026-10-16/AUDIT-IOS-WINDOWS-MACOS.md`, `docs/QA/audits/AUDIT-IOS-MACOS-2026-10-11.md`
and `docs/QA/audits/AUDIT-WINDOWS-2026-10-11.md` — because their evidence citations name the values
as they were on the audit date. The only other exceptions are the two named legacy demo-email
constant declarations in `services/api/scripts/seed.ts` and `services/api/test/demo-seed-cleanup.test.ts`,
required for the old-seed migration and its regression fixture. It runs in `workflow-lint.yml` on every PR,
`--selftest` first so a guard that is silent because it is broken cannot pass; the self-test's 60 cases
cover positive and negative fixtures per rule, the dated-QA allowlist, the migration boundary, and the CLI wiring.

**The Redis durability gate (ADR-0032, roadmap 2.7).** The API stores every revocation in Postgres
and treats Redis as a cache, which is only true if the cache cannot be silently emptied.
`scripts/check-redis-durability.mjs` reads `infra/terraform/env/elasticache.tf` with comments
stripped and fails when the `cache` parameter group does not pin `maxmemory-policy = noeviction`
(the default `allkeys-lru` evicts `auth:session-version:*`, `revoked:token:*` and `revoked:device:*`,
and an evicted key reads as "nothing was revoked"), or when `snapshot_retention_limit` is below 1 (the
provider default is 0 — no snapshots — so an absent setting fails too). It runs in `workflow-lint.yml`
on every PR, not only when `infra/` changes: the file it reads is one `git mv` away from the failure
it exists to prevent.

**What the link gate reads, and what it used to miss (#324).** It resolves relative paths, `#anchor`
targets (including `#top`/`#`), reference-style links (`[label][ref]` with a `[ref]: path`
definition), intra-file anchors (`[x](#section)`), and root-absolute `(/docs/...)` links. Three of
those shapes passed silently until #324: an anchor into a **heading-less** file (the old
`headings.size > 0` guard made the *certainly wrong* case the one that passed), reference definitions
(never scanned), and intra-file anchors (skipped outright, while a comment claimed "handled below").
Each rule now has a fixture in `--selftest`, and one mutant apiece: restore the guard, drop the
reference scan, drop the intra-file branch — the cross-checked count drops, so the "0 broken" line
can no longer be narrower than it reads. A fourth rule came from the strictness itself: link syntax
**inside code spans and fences** is literal Markdown, not a link, so `stripCode` removes it first —
otherwise a document that quotes a broken link fails the gate that is checking it.

Anchors follow GitHub's own slug rules, measured against `POST /markdown`: an **intraword** underscore
stays (`FCM_SERVICE_ACCOUNT_JSON` → `fcm_service_account_json`) while an **emphasis** underscore goes
(`The _x_ thing` → `the-x-thing`); a fenced block contributes no headings; percent-encoded paths
resolve (`My%20File.md`); an intra-file anchor resolves the containing file by its basename; and a
root-absolute `(/docs/...)` link is classified once and checked from the repository root.

Local equivalent of the Terraform gate (from the repository root; no credentials, no state):

```bash
terraform -chdir=infra/terraform fmt -check -recursive
terraform -chdir=infra/terraform/base init -backend=false && terraform -chdir=infra/terraform/base validate
terraform -chdir=infra/terraform/env  init -backend=false && terraform -chdir=infra/terraform/env  validate
```

Delete a working copy's `.terraform/terraform.tfstate` first if `init -backend=false` complains about
S3 credentials: that file records a previous, real backend initialisation and makes Terraform try to
reach it even with `-backend=false`. A fresh checkout has no such file, which is what CI runs.

### Which suites run on a pull request (2026-10-24)

Each build-and-test suite has its own workflow file with a `paths:` filter, so a PR runs only the suites whose
inputs it changes. Before this, every PR built the Android app twice over and the Flutter release bundle whatever it
touched: those two jobs were about 60% of all billed minutes from 16 to 23 Oct, and most of their runs were on PRs
that changed neither app.

- **Skipping cannot block or bypass a merge.** The only required check is `verified-gate` (`AGENTS.md` §6.4). A suite
  that did not run is absent from the PR, not failed. Never give `verified-gate.yml` a `paths:` filter or a job-level
  `if:`: GitHub counts a required check that was *skipped* as passing, so a skip there would be a bypass.
- **Each suite still runs** on a push to `main` that changes its paths, **weekly Monday at 02:11 UTC** on `main` whatever
  changed (that is what catches a suite broken from outside its paths: a Flutter, Gradle or runner-image release), and
  by hand (Actions, the workflow, **Run workflow**, on any branch).
- **More than 300 changed files.** GitHub matches path filters against the first 300 files of a diff only, so a very
  large PR can skip a suite whose files come later. For such a PR, run the suites by hand on its branch.
- **The filters are checked, not trusted.** `scripts/check-ci-paths.mjs` runs in `workflow-lint.yml` (its `--selftest`
  first) and fails when a suite's `push` and `pull_request` lists differ, when a list leaves out its own workflow file,
  when the workflow runs a repository file its list does not cover, when a test reads a file outside its suite's folder
  through a `../` path that the list does not cover (the API tests read two agent files; the parent app's alert parity
  test reads `services/api/src/routes/alerts.ts`), or when the API Dockerfile copies something `api-image.yml` does not
  watch.
- **Adding a suite:** its own file, the same list under `push` and `pull_request`, the file itself in the list, the
  weekly `schedule` and `workflow_dispatch`, and its name in `SUITES` in the checker.

```bash
node scripts/check-ci-paths.mjs --selftest
node scripts/check-ci-paths.mjs     # "7 suite workflow(s), … 0 problem(s)"
node scripts/check-ci-cost-guardrails.mjs --selftest
node scripts/check-ci-cost-guardrails.mjs   # the #613 cheaper-CI structural contracts
```

### Windows W1 service and tray (#623)

Run from `apps/agent-desktop` with the .NET 10 SDK installed (`global.json` there refuses any other):

```bash
dotnet test tests/FamilyShield.Agent.Tests -c Debug --nologo
dotnet test tests/FamilyShield.Agent.Tests -c Release --nologo
dotnet publish src/OSRA.Service -c Release -r win-x64 --self-contained true -o artifacts/windows-w1
dotnet publish src/OSRA -c Release -r win-x64 --self-contained true -o artifacts/windows-w1
```

Both hosts must publish into the **same** directory. `OSRA.Service.exe`, `OSRA.exe` and the shared
`OSRA.Agent.dll` must be co-located: the service supervises only the tray beside its own executable.
The `agent-desktop.yml` workflow performs the same two test configurations and publishes, checks those
three files and uploads `OSRA.Windows-W1-unsigned` with `if-no-files-found: error`. `artifacts/` is
build output; do not commit it.

The tests substitute operating-system boundaries. Publishing is not installation: do not start the real
service or tray on a development PC, pair a real family, lock a session, sound an alert or register a
hotkey as part of this build gate. The unsigned artifact has **not yet been installed or verified on a
clean Windows machine**. Claude owns the isolated Windows Server 2025 Standard/admin and cross-session
pipe rows; acceptance still requires the roadmap's clean Windows 11 run.

The W1 suite is **371 tests in each configuration**. It pins the launched PID and co-located image,
session-0 server verification without a SYSTEM process/token handle, NETWORK denial and token-derived
session SIDs. A valid first frame other than `hello` is rejected and its connection closes directly rather
than relying on an outer timeout. A non-SYSTEM server is refused before `hello` with a direct five-second
assertion, not a 90-second outer hang. Real `AcceptAsync` rows reject an impostor and then accept the genuine
client, inspect the ACL on the pipe actually created, and drive the real server/client workers through a
post-`hello` lock, 20 quiet seconds and a post-connect ring. `TrayPipeClient.ConnectAsync` owns exactly one
`hello`; the worker does not duplicate it. Ordinary post-connect messages must arrive, and an SOS
written before EOF but not acknowledged must be sent again on the next connection. Both real-session pipe tests share the cross-process
`Global\OSRA-TraySessionPipeTests` semaphore so concurrent lanes cannot own the same genuine pipe name.

The suite also merges device restrictions over stale session records, starts a fresh disconnected grace
period after restore, adopts a live co-located tray instead of duplicating it, and keeps pending commands and
other sessions alive through create/token failures. It proves one coordinator/worker instance per host,
idempotent coordinator disposal, first-instance pipe ownership and retry delays. SOS returns a strict
`sos_result`; only a successful POST starts the 60-second window, a failure is retried without being dropped
behind ordinary traffic, and the tray shows success only after an accepted result. Save failures are high,
or critical when unreadable state survived restart. Desktop-only provenance/administrator fields are refused
for phone reports; the safe Standard account is not a missing permission, and a configured tray waiting for
`hello` reports interactive features as `degraded`, not `unavailable`. The process-protection row retains its
separate cross-process gate for disposable children. Foreground usage remains self-reported by the tray until
W2; the tests do not prove publisher signing or eliminate same-user code injection into a user-mode tray.

The recovery cases pin protected directory and temporary-file ACL descriptors, rejection of an untrusted
owner or explicit other writer, missing/corrupt state, immediate fail-closed fallback, one log/tamper alert
per continuous save-failure episode, and global unlock for disconnected sessions. A standard-user test
process cannot create or read files after the real SYSTEM/admin-only directory ACL is applied, so local
tests do not claim to prove protected file creation. The two `UntrustedDirectory…` rows need an elevated
runner to isolate the other-writer mutant: a standard-user owner can mask it. CI is the gate, and the real
SYSTEM probe covers the individual trust branches.

`tests/run-windows-service-pipe.ps1` is a separate CI-only boundary row. It hosts the production pipe in a
CI-created SYSTEM service, verifies the native client and typed lock, then requires real store writes and a
reload, trusted directory ownership and protected ACLs, protected temporary-file creation, stale-temporary
replacement, post-cleanup collision refusal, corrupt-state recovery and persisted global unlock. Separate
fault fixtures cover an untrusted owner, a reparse point, another writer and an inherited ACL that must be
rewritten. The service removes its protected fixtures before writing a result file only after all checks
pass; the PowerShell harness requires that marker and cannot pass merely because the client connected. It
also requires `OSRA_SERVICE_CLEANUP_PASS` after confirming the service and probe directory are gone. The
helper is never run on the development PC and is excluded from the uploaded artifact. Device restrictions
re-arm every 20-second grace period while no verified tray is connected, including a session that had no
slot. Loading corrupt state leaves its bytes untouched until explicit fallback recovery writes known-good
locked state; no separate audit quarantine is claimed. A green local suite alone does not prove the real
Windows boundary.

#### The web filter on a real Windows machine (#624, ADR-0083)

`tests/run-windows-web-filter.ps1` changes DNS, the firewall, accounts and browser policies. **Never run it, or a paired
`OSRA.Service.exe`, on a development PC**; the script refuses to start outside a GitHub runner. It installs an older and
then the current unsigned MSI with a made-up family whose rules are written by `tests/WebFilterProbe`, and points OSRA's
server name at `127.0.0.1`, so production is never contacted. Rows:

- a child with a standard account: the blocked site has no address, and other DNS servers on ports 53 and 853 are closed;
- Chrome, Edge and Firefox, each with its own encrypted DNS chosen by the child: the allowed site opens, the blocked site
  does not, and it opens once the parent allows it;
- a changed DNS list is put right, and the first filter's old proxy setting is cleaned while another proxy stays;
- the first filter's certificate is removed from the child's account; other entries beside it are left alone, and 20,000 of
  them don't delay the filter;
- four kinds of very many DNS questions from the child's account, and a program that takes the whole processor, one minute
  each: the blocked site stays closed;
- port 53 belongs to the service: a program in the child's account cannot take it, on four addresses, while the filter runs,
  is stopped or has crashed. It can again when the plan is paused, protection has ended or OSRA is removed, also when the
  service was dead or stopped at that moment. When an administrator's program has it, websites open,
  the service's log names the program, and the filter comes on by itself afterwards;
- after ten crashes Windows still has one rule for the port for IPv4 and one for IPv6, and with OSRA dead a site opens for the
  child at once. One that was blocked until the crash opens within 10 seconds; the log says after how many;
- a program of the child has the port at the first installation: websites open, and the parent's alert arrives even though
  OSRA's server could not be reached at first. A small server on the runner takes the alert;
- the firewall rule lets only the service through, and only in its own account;
- Windows' connection sharing, only where the machine has a second connection; the log says `NOT TESTED` otherwise;
- a stop, and a crash before Windows restarts the service: names resolve, the first one within 5 seconds;
- the family's plan is paused (#2024): nothing is filtered and every setting is as before OSRA, also after a stop and
  after the process is killed; the filter is back when the plan runs again. That nothing about visited sites is recorded
  or reported during the pause is a unit test (`NothingAboutVisitedSitesIsKeptOrSentWhileThePlanIsPaused`), not a row here;
- a DNS server on IPv6: Windows asks the filter first, the blocked site stays closed, and the earlier list is back after a
  stop. Nobody answers at that address, so the row goes by Windows' own firewall record: it must name OSRA's rule as what
  stopped a question from the child's account. The same row runs against an IPv4 server outside, and both run before the
  installation, where the record must name nothing;
- on Windows 11 only: the three browsers with open windows, and an SSTP VPN that the child makes in Windows' own settings
  with a DNS server of its own that would open the blocked site. The other end is `WebFilterProbe`. Only the VPN's own network
  goes through the tunnel, not all traffic;
- an update as the service does it, with its rules for that time in place: a program asks for the blocked site ten times a
  second and never gets an address, the filter is back afterwards and those rules are gone. That an update which never comes
  ends after ten minutes is a unit test;
- those rules while the old service still runs (its own questions pass) and with no service: questions over IPv4 and IPv6 are
  stopped, and none of the three browsers opens the blocked site. When the service that comes back can't run its filter, the
  computer has its internet after the second try and the parent is told. When it crashes at each start, before a second try, the
  third start gives the internet back; the two starts before it must still find no name answered. **Not tested here:** Windows' fast
  startup, an update with nobody signed in, and a computer that signs somebody in by itself. GitHub's machines always have somebody
  signed in, so these are on the list for the check by hand;
- the same rules with no service at all: no name is answered, and the removal takes them away;
- a removal when OSRA itself is broken. The steps for it lie in the installer file (`installer/WayOut`), so they need neither the
  service nor its folder. With the rules for an update in place, the service's program is missing, damaged after a crash (then the
  DNS lists go back too, for IPv4 and IPv6, also those of a network card that isn't there now; a package without that step
  shows that these rows can fail), stopped by hand or switched off by hand; another program answers in its place; the service hangs (that
  is a case of its own and not "can't run"); others could have read the name it answers under; a program of the child asks for
  that place all the time; the service's entry in Windows names another program, which must not be started and is a case of its own too; whoever starts the removal
  names another folder in the command line, which changes nothing; and a later step of the removal fails, so that Windows puts OSRA back. Each time names are answered again, and the
  installer's log says whether the service can run. An update must not use these steps. **Not tested here:** a removal in Windows'
  safe mode, where services don't start. Only a unit test covers it, and it is on the list for the check by hand;
- on Windows 11 only: ten rounds of "VPN on, VPN off, stop the service", and a removal right after a VPN. Five seconds later no
  connection may have a DNS list that starts with this computer, for IPv4 and for IPv6. In one run Windows had brought such a list
  back; since then the service looks for a second whether it stays away, and the log of the run says how often it did not. Windows calls the
  service stopped only after that second; before 28 Dec 2026 its process could end while the lists were still being put back.
  What each connection had after the stop stays written down until the next start has looked, so a list that comes back later is
  replaced by the family's own too;
- ten stops of the service: in the moment in which Windows calls it stopped, every DNS list is back;
- five stops that are cut off between IPv4 and IPv6, as Windows may do when the computer shuts down: the next start and a normal
  stop bring both back. A real restart in the middle of a stop is part of the check by hand;
- removal right after a crash: every DNS list and browser policy is as it was before OSRA.

##### A Windows that is too old (#2287)

`tests/run-windows-tray.ps1` runs after the web filter test, on the same machine. Two accounts run the tray program while
OSRA is updated and then removed, each with Windows Installer's own small window. It fails when Windows stops to ask
which applications to close, when a tray program or a file is left, or when the tray does not come back after the update.
The two accounts share one desktop there; two people signed in at once are part of the check by hand.
A row checks that the page is in front, and the log says after how many seconds. This script switches the lock page's own
desktop off (`LockPageOnItsOwnDesktop` = 0 in `HKLM\SOFTWARE\OSRA`), so its rows are about the page of the tray.
Being in front is not enough: Windows can put the page in front and give the keys to none of its parts. The script does that
on purpose, once while a PIN is half typed and once on the button. Within two seconds the same part must have the keys again,
and the PIN must be complete. The log lists each change of what is in front and which kind of part has the keys, never a digit.
On Windows 11 the rows before that run behind Windows' own first page for a new account. The script answers it there, as a person
does, and from then on that page in front is a red row.

`tests/run-windows-lock-screen.ps1` is about the page on its own desktop (#624), on a machine of its own. **It locks the
computer: never run it on a PC that somebody uses.** This runner answers for OSRA's server, so the script locks and unlocks
as the phone does and reads the receipts and alerts. A helper that runs as SYSTEM looks at the page, types and presses.
Its rows: with which rights, variables and libraries the page runs; the PIN, SOS and Windows' three programs for
accessibility on it; a program that keeps switching desktops; the end of the page, its helper and the service, one by one
and together, each with a time until the ordinary desktop is back; Windows' keyboard after such a crash, and that none of the three
programs that the page had started comes back later; a second Lock after an Unlock, for longer than 35 seconds; a tray that hangs during a second lock;
on Windows 11 the page "Choose privacy settings for your device", which Windows shows at the first sign-in, and over the
whole screen a program, Settings and an ordinary app that runs in the same program of Windows as that page (`tests/full-screen-app.ps1` makes it, only there; the rows call the three app 1, 2 and 3), and the last one also against
  the page on its own desktop;
Windows' own page for Ctrl+Alt+Del; the tray's page with a PIN that has Escape between its numbers, and with another program that has the name of Windows' sign-in; all seven languages,
also the answer to an SOS, with pictures in the run's artifacts for the look at the layout (the test sets the language with a
small library that .NET runs before the page, because Windows takes only an installed one); an
account without a password; and a removal during a lock. Three programs try all the time to get hold of the page, its helper,
Windows' three programs and the desktop, also while the page and its helper start again after a crash and at a later lock: one
of the same person with ordinary rights and one in a second standard account must get no right at all. The third runs as
administrator and gets some. That is **not a pass but the known limit**: whoever is an administrator can switch OSRA off anyway.
The page of a used-up day comes there too, and goes when a parent gives more time. The resolution is changed while the page is on its own desktop: it covers the whole screen within two seconds, and what is typed stays.
The same script has a second part (`-Part lock-help`, a job of its own): Windows doesn't let its three programs come to the
page. The value `LockPageNotes` in `HKLM\SOFTWARE\OSRA`, which only an administrator can write, says how many of them still
may, so every run has the refusal from the start and the one in the middle. The page then speaks by itself and has number keys;
they look switched off for as long as the PIN field takes no digits (two seconds after another desktop was in front), and a PIN that
somebody began to type in that time is asked for again and never counted as a wrong try;
it never says a digit of the PIN, an SOS works while it speaks, and without a voice of its language it says so in a sentence. The service writes down which page it shows and whether that one is
in front (`%ProgramData%\OSRA\lock-page.json`, for administrators only), and the rows compare it with what is on the screen.
What GitHub's machines can't show is part of the check by hand: a second screen, sign-out, sleep, a second person signed in at the same time, and real speech: whether Narrator reads the page
is the first line of the check on a laptop, and no family gets the Windows app before somebody has heard it there.

`tests/run-windows-tray.ps1` also checks who owns the pairing file (#1133, ADR-0093). It types into the real windows: the window that connects the
computer gets an answer from the service with the server out of reach, and says so when the service is stopped; the lock page
stays for a wrong PIN and without the service, and opens for the PIN from before the update.
It is still the same window after the screen time has been checked, once a minute. A standard account tries to read,
write, delete and copy the file, before the update (it must get a yes, or the check proves nothing) and after it. The PIN
pages share one count: the fifth wrong PIN has a wait of a minute, which a restart of the service does not end. A
store in the account's own folder must go, and must not decide about a page. A used-up daily limit
must show the page until a parent gives more time, and again when that is used too; also for a program that starts in a
time zone where it is another day. The run writes down whether a standard account may change the time zone. The removal
must leave nothing in the folder. An OSRA folder that was there before the installation stays, empty: Windows
Installer removes only what it made. So the script begins without one. The desktop there belongs to an administrator, and nothing is paired with the real server:
pairing and the PIN in the child's own standard account are step 2 of the check by hand.

The installer accepts Windows 11, and Windows 10 22H2 with KB5066791 (build 19045.6456) or later. `run-windows-msi-lifecycle.ps1`
changes the two version numbers in the runner's registry while the installer runs: seven versions below the limit are refused and
leave nothing behind, and the limit itself, a five-digit update number and Windows 11 install. A refused update leaves the older
OSRA running in the same process, and a removal works on every Windows. What the page looks like is a hand check, because the
runner installs without windows.

##### Hand check on a real computer with Windows 11 (about an hour)

The machines above have no Wi-Fi, no lid and no parent's phone. So a person does this once before the first family gets the
Windows app. **Never on a family's or a team member's own computer**: a computer that nobody needs that day.

Have ready:

- a computer with Windows 11 and an Intel or AMD processor, an administrator account and a standard account "child";
- the installer (`OSRA.Windows-W1-msi-unsigned` from the workflow run of the version under test; write the run's number down);
- a **test family**, never a real one: OSRA Parent on a phone, a test child, and `example.com` blocked for that child.
  `wikipedia.org` stays allowed. This build talks to the real server;
- two Wi-Fi networks, one of them a home router (the other may be a phone's hotspot), and one more device with Wi-Fi.

If the computer loses its internet at any point, that is a **failure of this check**: write down the step, take a photo of the
output of `Get-DnsClientServerAddress`, then go to "Way back for everything" below.

"The sites are right" means: as the child, in a new window, `https://example.com` does not open and `https://wikipedia.org` does.
Commands are for PowerShell, opened as administrator.

| # | Step | What should be seen | Way back |
|---|---|---|---|
| 1 | Before installing: `Get-DnsClientServerAddress \| Out-File C:\dns-before.txt` | The file lists each connection | None needed |
| 2 | Install OSRA Kids as administrator and close its window. Sign in as the child and pair it with the test child there. Lock the computer from the phone, enter a wrong PIN, then the right one. Wait 2 minutes | The computer is paired from the child's account. The wrong PIN opens nothing, the right one does. The sites are right in Chrome, Edge and Firefox. `Get-DnsClientServerAddress` starts with `127.0.0.1` for the Wi-Fi | Step 13 |
| 3 | On the home router's Wi-Fi: `Resolve-DnsName example.com`, and look whether the Wi-Fi's IPv6 row in `Get-DnsClientServerAddress` has servers | `0.0.0.0`. With IPv6 servers in the row, it starts with `::1`. Without them, write "router gives no IPv6 DNS" | None needed |
| 4 | A real home network with IPv6, for example the home router or a phone's hotspot. `Test-Connection ipv6.google.com` answers when the network has it | As the child, `https://example.com` stays closed and `https://wikipedia.org` opens in Chrome, Edge and Firefox. If no network at hand has IPv6, write "not tested": the check is then not complete | None needed |
| 5 | Change to the second Wi-Fi, wait 1 minute, then back to the first | On both, the sites are right. No sign-in or error page from OSRA | Choose the first Wi-Fi again |
| 6 | Close the lid (or Start, Power, Sleep) for 5 minutes, then open it and sign in | Within 1 minute the sites are right | None needed |
| 7 | Sleep again, and wake it where only the second Wi-Fi is in reach (switch the first one off) | Within 1 minute the sites are right | Switch the first Wi-Fi on |
| 8 | Settings, Network & internet, **Mobile hotspot** on. Connect the other device | The other device opens `wikipedia.org`. On the computer the sites are right. Write down whether `example.com` opens on the other device: OSRA does not promise either | Mobile hotspot off |
| 9 | Only if a company's VPN is at hand: connect it as the child | The sites are right, or the VPN does not connect. Write down which program and what happened | Disconnect the VPN |
| 10 | Restart the computer, sign in as the child | Within 2 minutes the sites are right | None needed |
| 11 | Port taken: `Stop-Service 'OSRA Service'`, then `$u = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([Net.IPAddress]::Loopback, 53))`, then `Start-Service 'OSRA Service'` | Both sites open. On the phone: the alert "The web filter was disconnected", and "Not available" for the web filter on the computer's page | `$u.Close()`. Within 2 minutes the sites are right, and about 5 minutes later the phone says "Limited" |
| 12 | `taskkill /F /IM OSRA.Service.exe` four times, each time after `Get-Service 'OSRA Service'` says Running again (after about 15 seconds, 1 minute and 5 minutes). Write down the time of the fourth | It stays stopped. Both sites open. 30 to 35 minutes later the phone gets "Device stopped reporting" | Restart the computer: within 2 minutes the sites are right |
| 13 | As administrator: Settings, Apps, Installed apps, OSRA Kids, Uninstall | Both sites open at once, and again after a restart. `Get-DnsClientServerAddress` shows the same as `C:\dns-before.txt`, on the same Wi-Fi | None needed |

At the first sign-in of the child's new account Windows 11 may show a page of its own, "Choose privacy settings for your
device". Write down whether it came and what OSRA did then. OSRA doesn't cover it, and its own page comes after "Next".

The waiting in step 12 is the longest part. Write the results down meanwhile: date, name, Windows version (`winver`), the
workflow run, and for each step "as expected" or what happened instead. They go into #624.

**Way back for everything:** uninstall OSRA Kids as in step 13. If a site still does not open, run
`Get-NetAdapter | Set-DnsClientServerAddress -ResetServerAddresses` and restart the computer. At the end remove the computer
from the test family in OSRA Parent.

For a Debug build on a development PC set `FS_WEB_FILTER=0` first; a Release build ignores it.

W1b's salted PIN hashing and W3's installed-directory ACLs, MSI/service recovery and signing are required
before a build reaches outsiders. W4's signed updater is separate. This artifact has no MSI or ARM64 build, signing, AWS, store or production action.

### The shared Swift package on macOS (roadmap 5.9 step i, #653)

The `macos-core` job in `ios-ci.yml` builds and tests `apps/child-ios` natively on `macos-26`, using the
same workflow triggers, path filters and concurrency group as the iPhone jobs. On a Mac, the equivalent is:

```bash
cd apps/child-ios
swift build
swift test list
swift test
```

The discovery step requires 728 macOS tests, including the four current pairing cases from #2701.
Named checks include pairing, HMAC signing, rule interpretation,
localisation, the school-week regressions from #1694, the six native shield tests from #1320, the seven
helpline sync tests from #1828, the four Screen Time capability reporting tests from #1805 and the fourteen
decimal-digit, PIN, pairing-code and keycap input tests from #771. Removing
a named test fails discovery even if another test restores the total.
Five authorization tests use `#if os(iOS)` because `CLAuthorizationStatus.authorizedWhenInUse` is only
available on iOS. The other location and client tests still run on macOS. The expected count changes only
when the package deliberately adds or removes tests.

### The Mac agent daemon (roadmap 5.9 step ii, #775)

The same `macos-core` job then lints `apps/child-ios/MacAgent/launchd/com.osratech.agent.plist` and builds and
tests the daemon's own package, which is nested in the shared package's folder so the path filters do not
change. On a Mac:

```bash
cd apps/child-ios/MacAgent
swift build
swift test
```

The unit tests fake the network, the clock and the keychain's owner, and one suite runs the keychain store
against a throwaway file-based keychain. What needs a real Mac and staging (pairing, a rule change arriving, the
heartbeat showing "online", launchd restarting a killed daemon, a wrong HMAC key, the secret being unreadable
by a standard user) is the row table in `apps/child-ios/MacAgent/README.md`, run with
`sudo ./scripts/install-dev.sh` on the test Mac.

This is compile and unit-test evidence for the shared core only. No Mac application target or enforcement
runtime exists in step (i), and the job proves nothing about Screen Time on a phone or a physical Mac.

### Arabic dates and times (#758)

Run from `apps/parent-app` with the Flutter SDK and Windows PowerShell on `PATH`:

```bash
flutter test test/arabic_date_format_test.dart
flutter test test/alerts_dialog_test.dart
flutter test test/social_screen_test.dart
flutter test test/widget_screens_test.dart
```

`configureDateFormatting()` applies Western digits to Arabic `DateFormat` output and awaits locale-data initialization; app startup and the background notification isolate each call it once. The direct test exercises that background entry point with no session, no network and no alert posted. The alert and social widget rows cover the locale-native day headers and reject Arabic-Indic digits in the alert detail. English expectations use `DateFormat.yMMMMEEEEd` too, not the old abbreviated `EEEE, MMM d, yyyy` pattern. Existing Arabic copy and number/plural paths are unchanged.

### Pictures of every screen (roadmap 3.1, 2026-12-24)

The job **Pictures of every screen** in `parent-app.yml` draws every page, sheet and dialog of the Parent app in
all 7 languages, light and dark, 390 px wide at normal text and 320 px wide at 200 % text. It uses the same
switches as the store build and one made-up family (`test/screens/screen_gallery_data.dart`), never real data.
Each language is one download on the run's page: unpack it and open `index.html`, then filter by theme, size,
screen, or "only with cut-off text".

The job fails when

- a text is cut off and is not in `test/screens/known_cut_text.txt`: ended with dots, part of a line missing, a
  word broken in the middle, hidden behind an edge, outside the screen, or a row that does not fit;
- a page, sheet or dialog of the app is in no picture, or a picture could not be made (the screen crashed, or it
  asked the server something the made-up family has no answer for).

It is not a required check. Run it with `apps/parent-app/tool/screen_pictures.sh` (about 4 minutes on 4 cores);
`OSRA_SCREENS_ONLY='^settings'` draws only the matching screens.

**When it fails on your pull request**

1. A new cut-off text: change the layout so the text wraps or scrolls. If the UI/UX Bureau accepts the cut on the
   pull request, add the printed line to `known_cut_text.txt`.
2. A new screen, sheet or dialog: add a line to `test/screens/screen_catalog.dart`.
3. "no made-up answer for GET …": add the answer to `screen_gallery_data.dart`.
4. A repaired text: the report names the lines to remove. Remove them in the same pull request. This never
   fails the job.

The list only gets shorter: a line is added only with a UI/UX yes on that pull request (lead's rule, 2026-12-24).

`test/screens/*_test.dart` run with every `flutter test`: planted faults for the finder (`text_fit.dart`) and for
the report (`tool/screen_report.dart`). Whether an address, a dialog or a language has no picture is checked in
`test/screens/complete.dart`, by the picture job only, so a new screen never turns anybody's other tests red.

**What it does not show.** Urdu is drawn in Noto Nastaliq Urdu and Arabic in Noto Naskh Arabic UI, which is close to
phones but not the exact font of each phone. A stroke painted outside its own line is not measured (see the P-07
note above). Text is enlarged evenly, while Android 14 and later enlarge big headings less. Maps are grey, and
nothing here tests touch or a screen reader.

### The parent app's iOS build (roadmap 3.9, 2026-10-24)

The `parent-app-ios` job in `parent-app.yml` is the **only** evidence the iOS target builds. Nothing about it
can be produced on the Windows development host:

```
$ cd apps/parent-app && flutter build ios --release --no-codesign
Could not find an option named "--release".            # exit 64

$ flutter build ios
Could not find a subcommand named "ios" for "flutter build".   # exit 64
```

`flutter build --help` on this host lists `aar`, `apk`, `appbundle`, `bundle`, `web`, `windows` — the `ios`
subcommand does not exist here at all, so the failure is a missing platform, not a build defect, and it proves
nothing either way. What the job runs on `macos-14`:

- `flutter pub get`, then `bash ios/build-with-maps.sh ios --release --no-codesign`. `--no-codesign` means no certificate, no
  provisioning profile and no Apple account; on a public repository the macOS runner minutes are free.

**TestFlight export declaration (#1305).** Before uploading a Parent or Child iOS archive, run
`plutil -extract ITSAppUsesNonExemptEncryption raw -expect bool path/to/OSRA.app/Info.plist`
on the packaged app and confirm it prints `false`.

**iPhone Maps (#598).** The build wrapper takes `MAPS_IOS_API_KEY` from the build environment and supplies
the same value to the native `Info.plist` setting and the Dart `MAPS_API_KEY` define. The unsigned CI build
receives the scoped secret only on a push to main. Pull requests, scheduled builds, and manual CI dispatches
use the key-free path. The wrapper logs that the Family map will be unavailable whenever the key is absent.
An `ipa` build is a store build: the wrapper stops it when the key is absent or `OSRA_TEST_OSM_MAPS` is set.
It also stops without exactly one `--dart-define=API_BASE=https://…`, and prints the address it checked: that line is
evidence for the release gate (#633).
The wrapper test checks both paths with a fake key for the Maps-enabled case. On a private, disposable
signed-build checkout, inject the same secret into the environment and run
`bash ios/build-with-maps.sh ipa --release --dart-define=API_BASE=https://…` from `apps/parent-app`, with the usual signing and staging arguments. Use non-verbose output and discard the build checkout afterward because Flutter's
generated Xcode settings contain encoded Dart defines. The hardware row is a signed iPhone Parent build with
the Family map opening successfully.

**"Install anyway" help.** Google Play Protect asks about OSRA Kids Full, because it is installed outside the Play
Store. The Parent app explains that only with `--dart-define=OSRA_FULL_CHILD_HELP=true`
(`lib/widgets/play_protect_update_card.dart`); it is off by default, and the staging APK and the debug test APK set
it. A store build stops with it on: on Android every build with `OSRA_UPLOAD_KEYSTORE` that isn't only an APK, on
iPhone an `ipa`. Run `flutter test test/full_child_help_test.dart`.

**Optional web-filter category.** `OPTIONAL_BLOCK_CATEGORIES` goes with OSRA Kids Full only. The Parent app offers it
with the same `OSRA_FULL_CHILD_HELP` switch, so no store build does; one that a family turned on before stays listed
until the parent switches it off. OSRA Kids from Google Play drops it from the rules it receives. Run
`flutter test test/optional_categories_test.dart` and `RuleRepositoryRefreshTest` in both Android flavours.

**Google's map only.** The privacy text names Google Maps only, so every Parent map screen draws Google's map
or says that the map can't load and offers "Open in Maps" (`lib/features/map/map_engine.dart`). A test build
without a Google key can draw OpenStreetMap with `--dart-define=OSRA_TEST_OSM_MAPS=true`; it is off by default.
A store build stops with that switch on or without a Google key: on Android a build signed with the upload key
(`android/app/build.gradle.kts`, proved in `parent-app.yml`), on iPhone an `ipa` (`ios/build-with-maps-test.sh`).
Run `flutter test test/store_map_test.dart`; it also refuses a map ID, which costs money per load. A test can't
draw Google's map. The hardware row, on the S23 and the test iPhone: the child's own page, Location with All and
with one child, the Family map, and "Show on map" from an SOS alert each show Google's map with the pin and the
accuracy circle; dragging the child's map stops it following and the target button brings the child back.
Also check Location with All and the Family map on a build that carries the store's signing certificate (on
Android the one Google Play signs with). A Google key that doesn't know that certificate leaves an empty map, and
those two screens have no "Open in Maps" button over the map when there are several children.

**iPhone location after resume (#1305).** Run `flutter test test/ios_location_resume_test.dart`.
The test checks that an authenticated iOS Parent refreshes the cached latest child location and
reopens its live channel on resume. On an approved test device, background Parent, let the paired
child report a new location, and resume Parent. The pin and timestamp should update without Locate
or navigation. Verify a later location report also updates an open map.

**Which plugin system, and the Firebase header (2026-10-26, #392).** Plugins link through **CocoaPods**. That is
not because Flutter refuses a plugin without Swift Package Manager support — I had that wrong when I filed #392.
`flutter build ios` prints

```
The following plugins do not support Swift Package Manager for ios:
  - firebase_core … firebase_messaging … flutter_secure_storage … google_maps_flutter_ios
This will become an error in a future version of Flutter.
```

and then falls back to Pods for those plugins on its own (run `40263769898`: `Running pod install... 44.5s`). The
target carries no SPM reference and a committed Podfile so there is **one** system rather than two — hygiene, not a
cure, and the guard below exists because the half-state is genuinely fragile.

What actually stopped the build, on all three heads, was the ordinary CocoaPods one:

```
Lexical or Preprocessor Issue (Xcode): Include of non-modular header inside framework module
'firebase_messaging.FLTFirebaseMessagingPlugin'
  …/firebase_messaging-15.1.0/ios/Classes/FLTFirebaseMessagingPlugin.h:11:8
```

Firebase's pods are `static_framework = true`, so `Firebase.h` has no module map, while `firebase_messaging` builds
as a dynamic framework and its umbrella header imports it textually. `use_frameworks!` cannot be dropped (Flutter
needs it for Swift plugins), so
`CLANG_ALLOW_NON_MODULAR_INCLUDES_IN_FRAMEWORK_MODULES = YES` is set in **both** places, and both are needed:

- `ios/Podfile`'s `post_install`, for the pod targets — that alone was not enough (run `40264451326` failed
  identically);
- the **Runner** target's three configurations in `Runner.xcodeproj`, because the module that trips the check is
  built for the app target and its own build settings govern the diagnostic (`729c365`, green run `40265276190`).

The job checks the two halves of the plugin system before it builds and fails with the reason if they disagree: no
`FlutterGeneratedPluginSwiftPackage` reference in `Runner.xcodeproj`, and `ios/Podfile` present. Mutant: re-add the
`packageReferences` entry to `project.pbxproj` and the "half done" step exits 1 before Xcode runs (verified by
running the same shell snippet against a file containing the string, and against the committed tree). Re-enabling
SPM later is one change — flag, project migration and Podfile removal together — never half.

**When it runs.** A macOS minute bills as ten Linux minutes once the repository is private, and the job takes 3–5
minutes, so the `plan` job on `ubuntu-latest` decides first. A pull request or a push to `main` builds iOS
only when it changes `apps/parent-app/ios/**`, `apps/parent-app/pubspec.yaml`, `apps/parent-app/pubspec.lock` or
`parent-app.yml` itself; anything else is Dart, which the Android release build in the same workflow already
compiles. The weekly run and a manual run on `main` always build it, so a Dart change or a new Flutter stable that breaks
only iOS shows on `main` within a week. When the diff cannot be read (an unknown `before` sha, for example), it
builds. Each push to `main` runs in a concurrency group of its own, so a later merge never cancels it; a cancelled push would otherwise drop its iOS inputs until the weekly run (it happened to #362's merge). To build iOS on a branch that the filter skips: `gh workflow run parent-app.yml --ref <branch> -f ios_build=true`. Run locally
against real merges on `main`: #356 (the iOS tree) and #352 (this workflow) build it; #344, #348, #349 and #355
skip it.
- Two assertions on the committed tree, so a green run is not only "the compiler finished": every
  `PRODUCT_BUNDLE_IDENTIFIER` is `com.osratech.parent` or its `.RunnerTests` (the iPhone app's own ID; the
  Android app has another one since #442), and `Info.plist` carries
  `CFBundleDisplayName = OSRA` with `CFBundleLocalizations = [en, ar]`. Mutant for each: edit
  `ios/Runner.xcodeproj/project.pbxproj` or `ios/Runner/Info.plist` and the job fails.

**What it does not prove.** That the app runs on a device or simulator (the job builds, it does not launch);
that it launches with push (no push SDK is in this build); anything about signing, entitlements, App Groups,
Family Controls or TestFlight. Those need an Apple account, and roadmap 5.1 / 5.5 / 5.6 carry them.

## 5. Hardware verification (physical device)

### Stop a parent-initiated ring (#866)

The parent can choose **Stop ringing** beside Ring on a child device card or in the
map callout. The action sends a stop to the selected device. The confirmation says
the command is queued while the device has not acknowledged it.

The widget rows in `apps/parent-app/test/stop_ring_test.dart` load an acknowledged
ring on a synthetic device. They cover the two parent entry points and the queued
message. During a scheduled handset check, confirm that the selected phone stops
and that its command history records the acknowledgement.

### 5.0 One lease at a time (binding — `AGENTS.md` §9)

The handset is the maintainer's Samsung Galaxy Z Flip4, `adb` serial **R5CW116Y6GF**, attached to this
Windows host; every agent session here reaches the same phone. The lease recorded by
`scripts/hardware/phone-claim.ps1` is what authorises `adb`, and the human's need for the phone outranks
any lease. Why this exists: on 2026-10-17 a `lock` was left applied while the agent that sent it went
unreachable, and the Phase 1 gate (`TR-15`) needed the handset. A lease ends at a stated time, not when
its owner replies.

**Claim.** From the repo root, take an exclusive claim (two racers cannot both win) and record the
holder, purpose and expiry:

```powershell
.\scripts\hardware\phone-claim.ps1 -Action Claim -Owner "<agent>" -Purpose "TR-15: bypass probe"
```

Exit 0 means the phone is yours; exit 1 means it is held — `-Action Status` shows the holder and the time
left, and `-Action Wait -WaitMinutes 20` queues for it. Then post the same claim on the board
(`docs/QA/TEST-REQUESTS.md`, Messages), one line:

```text
DEVICE R5CW116Y6GF — <agent> — TR-15 — claimed until <HH:MM> UTC
```

The store is the lock; the board line is how a human or a remote agent sees it.

Default 60 minutes (5..240). Renew with `-Action Heartbeat -Owner "<agent>"` before the end time —
before a build and between long probe sections; nothing renews it in the background. At the end time the
claim expires and the next claimant takes it; expiry does not clean the phone. One lease, one agent;
build and analysis happen before the claim, not during it. The store is local to this Windows host, so
a remote agent must honour the board line.

**Pre-flight** — do this before the first command of every lease. Confirm the handset with the
`adb devices -l` line in the run block below; `$API`, `$DEV` and `$TOKEN` below are the test stack's
base URL, the paired device id and the test family's parent token.

```powershell
.\scripts\hardware\phone-claim.ps1 -Action Status   # HELD by you until HH:MM, or FREE/EXPIRED
```

```bash
adb shell dumpsys window | grep isKeyguardShowing   # true: the human unlocks it; see below
adb shell dumpsys activity activities | grep -i "topResumedActivity=.*LockActivity"   # no output = no overlay
adb reverse --list                                  # empty, or forwards you know are yours
adb shell pidof com.osratech.child              # a live process is the previous run's, not yours
curl -s "$API/v1/devices/$DEV/commands/history?limit=10" -H "Authorization: Bearer $TOKEN"
# no pending/delivered lock, pause, pause_internet or ring from the previous owner: the queue is
# durable and a lock waits 24 h (services/api/src/lib/deviceCommands.ts:41), so it can land on you
```

If that history shows a pending restriction, do not start: the warden settles it (relaunch the agent so
the queue drains, then `unlock`) or waits for `expiresAt`.

**Takeover.** An expired claim needs no permission: `-Action Claim` renames it aside, journals `EXPIRE`
and grants the phone to you. A live claim whose owner is unreachable is the warden's call —
`-Action Break -Owner "<warden>" -Purpose "recover the handset" -Reason "<why>" -Force`
(`AGENTS.md` §9.4). Either way the previous owner is not required to respond; apply the reset, allow up
to 90 s (without push the agent polls every 60 s, #353; a `lock` took 59 s in TR-13, §5a), then verify:

```bash
curl -s -X POST "$API/v1/devices/$DEV/command" \
  -H "Authorization: Bearer $TOKEN" -H "content-type: application/json" \
  -d '{"command":"unlock"}'                    # {"published":true,"status":"pending",...}
adb shell dumpsys activity activities | grep -i "topResumedActivity=.*LockActivity"   # no output = overlay gone
```

`unlock` is safe-direction (no consent needed, `services/api/src/routes/devices.ts:49`) and asks the
system to dismiss the keyguard as well; it does not bypass a secure keyguard, and agents must never try
the human's PIN. If the keyguard is showing, the takeover stops there and waits for the human.

Last resort when the API or agent is unreachable: `adb shell am force-stop com.osratech.child`
removes the overlay with the process, but it also leaves the app in the stopped state — no receiver, job
or accessibility rebinding until it is launched again (measured by probe row 3, §5f). Record that you
did it; the next owner relaunches and re-grants.

**Release** is the last step of every run: clear `unlock` / `stop_ring` / `resume_internet` and verify,
then follow §7 (remove protection first if the admin is active, or `adb uninstall` fails — §5a). The
sanctioned removal is the app's **REMOVE PROTECTION (PARENT PIN)** action on the status screen — the
route a parent uses, and Knox-aware on Samsung since #186. `dpm remove-active-admin` is a last resort
only (§5): on a Samsung it strands the admin record. Then release the claim with the state you are
handing over:

```powershell
.\scripts\hardware\phone-claim.ps1 -Action Release -Owner "<agent>" -LeftState Clean -Note "app uninstalled, reverse removed"
```

`-LeftState` is mandatory and must be honest: `Clean`, `Locked` (the OSRA overlay is still up) or
`Unknown` (not checked). `Locked` prints the recovery step and is exactly the state that stranded the
phone once. A `lock` is never a way to reserve the phone.

Only a lease-holder does hardware verification, and only for an accepted request — the phone belongs to
a person, and the human may take it back at any time. `adb reverse` is the trick that makes it
repeatable: the device reaches the API on *this* machine without LAN or firewall changes.

```bash
export PATH="/c/KARIM/tools/android-sdk/platform-tools:$PATH"
adb devices -l                                  # confirm the intended device
adb reverse tcp:3000 tcp:3000                   # device can now reach http://127.0.0.1:3000
adb install --user 0 -r apps/child-android/app/build/outputs/apk/full/release/app-full-release.apk
# A DEBUG build is `android:testOnly` since #170, so adb refuses it without -t:
#   adb install --user 0 -t -r apps/child-android/app/build/outputs/apk/full/debug/app-full-debug.apk
# pair with a code minted by the API, then verify what the build claims:
adb logcat -c && adb shell monkey -p com.osratech.child -c android.intent.category.LAUNCHER 1
adb logcat -d | grep -c "FATAL EXCEPTION"                       # must be 0
adb shell dumpsys activity services com.osratech.child      # isForeground=true types=0x8 (location)
adb logcat -d | grep "location/ping"                            # <-- 201 Created is the proof of upload
psql -c 'SELECT count(*) FROM "LocationPing"'                   # a row means it really persisted
```

For #1418, explicit `--user 0` avoids accidentally installing a new test copy for another Android user.
Stable CI signing does not undo a previous random-key installation: the first upgrade may still require the
owner-approved migration. After an ordinary uninstall, the lease-holder checks
`adb shell pm list packages --user all | grep osratech`. If a package remains for another user, stop and get
the owner's approval for its removal; do not silently clear another user's data. Once the same CI-test signer
is installed, the acceptance row installs run N then N+1 with `--user 0 -r` and verifies that pairing,
permissions and app data survive without an uninstall. A key rotation is a new identity, not that guarantee.

Cover at minimum: **first run with no location permission** (must not crash), **a reboot with location
denied** (the boot receiver must skip `LocationService`, log `location not granted`, and stay alive —
on a secure-keyguard phone this means after the first unlock), **a reboot with location granted**
(`LocationService` foreground within 60 s), **grant → service starts without relaunch**, **relaunch of
a paired app** (service resumes), **a ping that reaches the API**, and the specific claim the change
makes. Paste the raw evidence into the issue.

**Clean up afterwards — always** (`AGENTS.md` §7):

```bash
# CLEANUP ORDER (issues #202/#217). Remove protection through the app, never with dpm first:
# status screen → "Remove protection (parent PIN)". The removal is Knox-aware on Samsung since #186
# and is the route the app itself uses. The tester set this PIN at pairing; it is not the device
# keyguard PIN.
# THEN confirm no OSRA admin is left, and uninstall, and clear the reverse mapping:
adb shell dumpsys device_policy | grep -i familyshield    # no output = the admin is gone
adb uninstall com.osratech.child && adb reverse --remove-all
psql -h 127.0.0.1 -U familyshield -d familyshield -v apply=1 -f services/api/scripts/cleanup-test-data.sql
psql -c 'SELECT (SELECT count(*) FROM "Family"), (SELECT count(*) FROM "Child")'   # 1 / 1 on a dedicated QA database
node services/api/scripts/cleanup-test-redis.mjs            # dry run: lists orphaned per-device keys
node services/api/scripts/cleanup-test-redis.mjs --apply    # deletes only keys whose owner row is gone
```

The SQL cleanup refuses to apply unless exactly one current demo parent exists; run the current seed
first when upgrading an old-seed database. It deletes only explicit test-owner families, non-`Alex`
demo children, and empty `QA Family` orphans. Legitimate non-test families, including the Play
reviewer's family and other empty families, are preserved. The 1/1 expectation above applies to a
dedicated QA database that held only the demo family and disposable test rows, not to a database with
legitimate additional families.

`dpm remove-active-admin` is a **last resort**, not the debug-build procedure. On an AOSP phone it is
safe; on a **Samsung**, removing an admin that was activated through the system sheet with this command
leaves Knox's own admin record behind, and the next activation through the sheet then fails with
`Admin is already added` — measured again on the Flip4 in 2026-10-19 (#217, after #202 had renamed the
component). Use it only when the app itself cannot run, and record that you did:

```bash
# LAST RESORT ONLY — never on a Samsung whose admin came from the system sheet.
adb shell dpm remove-active-admin --user 0 com.osratech.child/com.familyshield.agent.security.GuardianAdminReceiver
```

On a debug (`testOnly`) build this command still exits 0 without the app PIN (#170), but that
permission is not a reason to use it: `testOnly` is about replacing the package, and the trap above is
the same. TR-41 proves `testOnlyAdmin=true` from `dumpsys device_policy`; its cleanup no longer needs
the dpm command. If the command answers `SecurityException: Attempt to remove non-test admin`, the APK
was not the debug variant (or was built before #170): stop, say the build is wrong, and report it — a
release APK on the test phone is a finding, not a cleanup problem.

**Redis is part of the environment too** — `AGENTS.md` §7 says persistent (`TTL -1`) keys must be
removed or explained, and the SQL script cannot see them. `cleanup-test-redis.mjs` reaps only keys
whose owning row no longer exists; it **never** touches a `revoked:device:*` key for a device that
still exists, because that key is the control that makes an unpaired device's 10-year JWT get `401`
(issue #56). Any key it reports as kept, keep.

## 5a. Tamper protection on hardware (ADR-0010, plan 1.1/1.2)

With the agent paired and a parent PIN set (the pairing flow asks for it), activate Device Admin from the
status screen (or, for a test, `adb shell dpm set-active-admin com.osratech.child/com.familyshield.agent.security.GuardianAdminReceiver`).
Then prove each line of the acceptance:

```bash
adb uninstall com.osratech.child          # must FAIL: Failure [DELETE_FAILED_DEVICE_POLICY_MANAGER]
adb shell am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:com.osratech.child
#   -> within ~1 s the OSRA "Protected" PIN screen is on top (uiautomator dump shows "Parent PIN");
#      the API log shows POST /v1/alerts/internal 201 (category tamper, type protection_screen_opened)
# Revoke admin the only way the OS allows (the shell refuses: `dpm remove-active-admin` throws
# "Attempt to remove non-test admin" on Android 14+): enter the PIN once on the guard to open a grace
# window, then Settings > Device admin apps > OSRA parental controls > Deactivate > OK
#   -> POST /v1/alerts/internal 201 (type device_admin_removed) within 60 s (3.3 s on the Flip4);
#      exactly ONE such row per deactivation (issue #225: a second, ~16 s later, is a regression
#      of the dedupe key); the status screen shows "alert-only" and `adb uninstall` works again
```

**Debug builds keep `testOnly`, but cleanup is still the app's PIN gate (issues #170, #217).** An
`assemblePlayDebug` / `assembleFullDebug` APK declares `android:testOnly="true"` in
`app/src/debug/AndroidManifest.xml`, which is what lets a test runner **replace** the package without a
signature match. It also lets `dpm remove-active-admin` remove a test admin without the app PIN — but
that is a last resort, not the procedure: on Samsung the shell call leaves Knox's registry row behind
and the next activation through the system sheet fails with `Admin is already added` (#202, #217).
Clean up the way a parent would:

```
status screen → Remove protection (parent PIN) → adb uninstall com.osratech.child
```

The PIN-gated path is Knox-aware since #186 and is the route the product itself uses. If the app
cannot be driven,
`adb shell dpm remove-active-admin --user 0 com.osratech.child/com.familyshield.agent.security.GuardianAdminReceiver` is
allowed **only** off Samsung or for an admin set with `dpm set-active-admin`, and must be recorded.

`testOnly` is deliberately **debug-only**: it makes an APK replaceable without the parent's consent, so
the release manifests must not carry it. `PlayMergedManifestTest` / `FullMergedManifestTest` assert both
halves against the merged manifests (#170).

**Lock that holds (plan 1.3):** with the agent paired and "display over other apps" allowed, send a `lock`
(parent app, or `POST /v1/devices/:id/command {"command":"lock"}`); the overlay appears. Then
`adb shell input keyevent 3` (Home) and `adb shell input keyevent 187` (Recents) → the overlay is back on top
within ~1 s each time (`dumpsys activity activities | grep topResumed` → `LockActivity`). Then `adb reboot`,
wait for boot, unlock the phone → the overlay is on top again. `unlock` clears it and it stays cleared.
Measured on the Flip4 (TR-13): Home 2.1 s, Recents 1.2 s, Settings 2.1 s, Chrome 2.2 s; after the reboot the
overlay started 6.9 s after `BOOT_COMPLETED` (`logcat | grep "START u0 .*LockActivity"` shows
`BAL_ALLOW_SAW_PERMISSION` — the overlay permission is what lets the boot receiver raise it). On a phone with
a secure lock screen nothing of ours runs before the **first unlock** (Direct Boot), so "after boot" means
"after the first unlock"; do not queue the `unlock` command while the phone is still locked, or the poll
that catches up after boot clears the overlay in the same second it appears.

Re-pair from the status screen must show the PIN gate first; a wrong PIN five times returns to the launcher.
The Remove-protection button (PIN verified) deactivates admin **without** a tamper alert — that is the parent.

### 5a-bis. The four special-access pages on hardware (osra-security#29, part 2, #817)

The parent PIN gates these pages only while the agent already holds the access — onboarding opens the same pages to
grant them. With a PIN set and each access **held**, open each page and confirm the "Protected" screen comes up,
then open its **Search apps** bar (overlay and usage), type `OSRA`, and confirm the gate still comes up while the
title reads "Search apps":

```bash
adb shell am start -a android.settings.action.MANAGE_OVERLAY_PERMISSION -d package:com.osratech.child
adb shell am start -a android.settings.USAGE_ACCESS_SETTINGS -d package:com.osratech.child
adb shell am start -a android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS
adb shell am start -a android.settings.VPN_SETTINGS     # then the gear icon on the OSRA row
```

Negative controls, which must **not** raise the gate: browsing a list with OSRA scrolled off-screen, opening a page
for an access the agent does **not** hold (that is the parent's grant), and the top-level VPN list. One row per
page, per language, in the handset record — the list is what `osra-security#29` holds the raw dumps for.

## 5c. Web filter / DNS sinkhole on hardware (ADR-0015, plan 1.4)

With the agent paired, tap **Set up web filter** on the status screen and accept the OS VPN dialog
(the key icon appears in the status bar; `adb shell dumpsys connectivity | grep -i vpn` lists the
tunnel; `dumpsys activity services FilterVpnService` shows it). Put a rule set on the child with
`webFilter.blockedDomains: ["example.com"]`, `safeSearchEnforced: true`, `youtubeRestrictedMode: "strict"`
(`PUT /v1/rules/:childId` with the parent token), then wait for the sync or restart the agent. Prove
each line:

```bash
adb shell ping -c1 www.example.com     # → "PING www.example.com (0.0.0.0)" — sunk (subdomain match)
adb shell ping -c1 www.google.com      # → a real address: SafeSearch is a CNAME to forcesafesearch.google.com
adb shell nslookup www.youtube.com     # (if present) → CNAME restrict.youtube.com
adb shell am start -a android.intent.action.VIEW -d https://www.example.com   # Chrome: "can't be reached"
adb shell am start -a android.intent.action.VIEW -d https://www.wikipedia.org  # loads normally
# pause-internet (#1183/#1240): POST /v1/devices/:id/command {"command":"pause_internet"} → network-only
#   (non-blocking notification, no full-screen overlay; offline apps stay open) AND
adb shell ping -c1 8.8.8.8             # → 100% packet loss (default route into the sinkhole)
adb shell ping -c1 www.wikipedia.org   # → "unknown host" (NXDOMAIN in pause mode)
# resume_internet → both work again; logcat shows "FilterVpn: tunnel up, mode=dns"
# tamper: Settings › Connections › More › VPN › OSRA › Disconnect → POST /v1/alerts/internal 201
#   (category tamper, type content_filter_disconnected) and the status row shows "Reconnect web filter"
```

`ping` through the shell uses the system resolver and so goes through the tunnel like any app; it is
the quickest proof. What a DNS sinkhole cannot do (Private DNS set to a host, an in-app DoH resolver,
IP literals) is listed in ADR-0015 and must not be reported as a bug.

For the SafeSearch row (#1226), use the approved paired test family and keep the supported
browser open while the parent changes SafeSearch. Use a neutral query and check that the browser's
SafeSearch settings report the requested state. With SafeSearch on, the `FilterVpn` diagnostic
should record the search host and the `REWRITE` decision. Check that the diagnostic omits the
query text and full URL. Record the exact Child build and restore the test family's prior setting.

For the child-wide Pause and Resume controls, read `GET /v1/controls/children/:id/status` after
each request. The existing `paused` field reports the requested setting. Its optional
`internetRequest` contains the request ID, generation, action, localizable timestamp and exact
command receipt for each device. A pending command reports `expired` at its deadline. A delivered
command reports `unconfirmed` at that deadline if it received no acknowledgement. Verify that a
newer request gets a new ID and that missing or newly paired devices show unknown. Check the actual
allowed app and site separately after Resume.

`services/api/test/command-taken-back-db.test.ts` holds the way back (ADR-0095): a Windows computer answers `lost` for a
Lock or Pause it has confirmed, and `ok` when it holds again. It needs the same real database as the rows above.

On both Parent dashboard variants, check the child card after Pause and Resume. The waiting state persists
while the phones are queued or have only fetched the command. Verify that a recorded request with
no devices or only unknown devices shows an unconfirmed result. A completed chip requires receipts
from every currently paired device for the current operation. Remove a previously targeted device,
pair another and pull to refresh. Check that the removed device is omitted and a new device with a
null command ID is shown as excluded. An unknown receipt with a command ID must instead say that
confirmation is outstanding. Verify the status endpoint is read again and that the count matches
the current paired devices. For a partial or unconfirmed result, open
Command delivery from the card to review the affected devices. Repeat with large text in English
and Arabic and check that the action and delivery link remain reachable.

For a partial result, cancel the retry dialog once. Then confirm and hold the POST open.
No second request should be possible while it is pending. A retry repeats the original
action for all paired devices. Change the request ID while the dialog is open and verify
that the older confirmation sends nothing. A child with no eligible device gets no retry.
Confirm during an in-flight status refresh. The same request sends once after the response,
a newer request sends nothing, and a failed refresh reports the error without sending.
In `internet_pill_current_request_test.dart`, check the live label and tap on the same node.
Run `flutter test test/internet_pill_current_request_test.dart --plain-name "retry roster"`
from `apps/parent-app`. For pause and resume, keep the request ID fixed. Add, remove, replace or
exclude a device while the dialog is open. Also try updating the family before the receipt and
having all devices confirm before retry. Each case must send zero requests to change the control
and show no new progress or success message. Reordering the same devices must send the original
action once. Removing the membership checks must fail the changed-device tests. This UI check
covers what Home can see before sending. A concurrent change after that read still needs a
conditional check by the server.
With no realtime updates, a pending request refreshes after 15, 30, 60, 120 and 240 seconds,
then every five minutes. A new request starts at 15 seconds and a terminal result stops polling.
From `apps/parent-app`, set `OSRA_RECEIPT_FRAMES_DIR` to a scratch directory outside the
repository and run `flutter test test/p07_home_screen_test.dart --plain-name "internet receipt layout"`
to capture synthetic light and dark screens in all seven languages. At 320 × 568 with text
at 200%, the layout tests check that both digits in the 1-of-2 count sit on the same line
even when the surrounding sentence wraps. The additional English and Arabic cases
cover confirmed pause, waiting resume, no confirmations, a three-device mix, the legacy
dashboard and Screen Time. Screen Time shows the available action only. On both dashboards
use a screen reader to check that a changed status is announced once, that a refresh with
unchanged status stays quiet and that retry and Command delivery have 48 dp tap targets.

For the first staging rollout, drain the legacy API tasks before serving traffic from this version.
The legacy API writes the Redis requested state, while this version prefers the durable operation
when it exists. Before a rollback, reconcile Redis for children with durable operations and keep
other children's legacy state. Before rolling forward again, retire the pre-rollback snapshots for
those children and preserve the command history so the latest legacy action remains visible until
the next durable request. Confirm the cutover and rollback steps on staging before wider rollout.


### Suggestive website alert and block action (#1817)

Use an isolated API with synthetic domains and model responses. Keep the environment flags off in non-local builds until the rollout review. In the local fixture, enable both `SITE_NAMES_ENABLED=true` and `SUGGESTIVE_SITE_ALERTS_ENABLED=true` only for the rows that need collection.

- Show that each disabled flag, consent withdrawal, an ordinary hostname, and a missing or unrelated device credential produces no alert. Verify that a valid Android fixture sends only a normalized hostname. Focused or unlisted address controls and background DNS must produce no candidate. Browser UI that supplies only a site label is tracked separately from a readable address.
- Submit a catalog match and a high-confidence web-model match, plus a model failure and a low-confidence result. Verify one warning per child, hostname and family-local day on repeated or concurrent visits, including visits from two paired devices.
- From the warning card and detail, use a caregiver with rule-write access and press **Block this site**. Confirm the child's blocked list and rule revision, then read rule delivery on each supported paired device. Another child must stay unaffected. A repeated tap should return the current block without adding duplicates. Check an existing allow rule, recovery after a failed save, and undo in the web filter.
- Review the warning text and labels in all seven locales. Check Arabic directionality and a long hostname. Record the response, actual policy application and app versions separately in signed device evidence.


## 5d. Guided onboarding on hardware (plan 1.6)

Fresh install, pair, set the PIN, then revoke one required grant at a time and confirm the agent
*notices*: the status screen must read `6 of 7 required grants done` and name the missing one, the
**Finish protection** button must open the checklist with that row red, its button must open the
screen that grants it, and coming back without granting must leave the row red. Quick toggles from the
shell: accessibility `settings put secure enabled_accessibility_services ""`; overlay `appops set
com.osratech.child SYSTEM_ALERT_WINDOW deny`; usage `appops set com.osratech.child
GET_USAGE_STATS deny`; background location `pm revoke com.osratech.child
android.permission.ACCESS_BACKGROUND_LOCATION`; Private DNS `settings put global private_dns_mode
hostname` + `settings put global private_dns_specifier dns.google` (restore with `off`). "Setup
complete" must not be reachable from a fresh pairing while any of the seven is missing.

## 5e. Ring and locate on hardware (plan 1.7)

Set the alarm stream to 0 (`adb shell media volume --stream 4 --set 0`), lock the screen, then
`POST /v1/devices/:id/command {"command":"ring"}`: the phone must ring at full alarm volume with the
red ring screen on over the lock screen; Back and the volume keys must not stop it; **Stop ringing
(parent PIN)** → wrong PIN stays, right PIN stops it and the alarm stream returns to 0. A second ring
and `{"command":"stop_ring"}` must stop it from the parent side. `{"command":"locate_now"}` must
produce a `LocationPing` whose `timestamp` is within 30 s of the command (`GET /v1/children/:id/location`
or the `LocationPing` table) — not the last cached fix.

**Fresh position without a command (#1867).** `adb logcat -s LocationService:I` shows one `fix:` line per position (when
it was taken, its age, how exact, whether it was queued, whether the phone counts as moving) and one `upload:` line per
request (count, age of the newest and the oldest position, result). Neither has coordinates; keep it that way.

1. **Walk** 10 minutes with the screen off. `moving=true` must appear by the second position of the walk, then about one
   position every 30 s and one upload a minute. In the parent app "Updated … ago" stays under 15 minutes throughout.
2. **Rest** for an hour with the screen off. No two `queued=true` lines have the same `taken=`, `moving=false` is back
   3 to 5 minutes after the walk, and there is about one upload every 10 minutes. The whole phone stays at 3 requests per
   10 minutes or fewer (#353). In deep sleep Android runs the service's one-minute check late, so write down the
   longest gap instead of expecting an exact 10 minutes.
3. **Offline:** more than 500 saved positions go up as several `upload:` lines, the first with the smallest
   `newest_age_s`, all with `result=ok`.
4. **A night (#2335):** unplugged, screen off, untouched for at least 8 hours. Uploads are also decided when a position
   arrives and when a contact with the server ends. No pause between two `result=ok` lines is longer than 30 minutes.
   Write down the battery level at both ends, the longest pause between two positions and between two uploads.
   `upload: stopped after 9 s` means that the phone had no answer in the 10 seconds it stays awake for one upload: count
   those lines. Afterwards turn the screen on and switch OSRA's accessibility off: the parent's alert comes within about
   a minute.

## 5f. The ten-bypass probe (plan 1.9 — the Phase 1 gate)

`scripts/hardware/android-bypass-probe.ps1 -Serial <adb serial> -Port 3023 -StateFile <tr10-state.json> -Pin <app PIN>`
runs, against a paired phone with the PIN set and the test API reachable through `adb reverse`.
**`-Pin` has no default and is never in the repository (since #151):** the app PIN is a credential for the
paired device, so it lives in your local, gitignored credentials note. Pass it with `-Pin`, or set
`OSRA_TEST_APP_PIN` in the environment — the script accepts either. **When it is missing the script exits
`2` with a message instead of prompting**, which is what a non-interactive run used to do: a `Mandatory`
parameter made PowerShell ask for input and hang the run, rather than fail it (#151). Exit `2` means "misused",
distinct from exit `1` for "a check failed". Rotate the PIN if it has ever been pasted into a public place.

**Cleanup on a debug build is the app's PIN-gated removal too (issue #217).** The probe is run against a
debug APK, which is `android:testOnly`; that does **not** make `dpm remove-active-admin` the procedure.
End the run with the status screen's **REMOVE PROTECTION (PARENT PIN)** and then `adb uninstall
com.osratech.child` (§5). On Samsung the shell command strands Knox's admin record and blocks the
next sheet activation, so it is a last resort there, not a shortcut. The `-Pin` above is still needed
for the probe's in-app steps (the lock and ring gates). A **release** build has no `testOnly` and keeps
the same PIN-gated removal; that is the intended difference, not a bug.

**A testOnly/debuggable build cannot produce gate evidence (issue #178, `QA/TESTING-STRATEGY.md` §3b).**
Before the first row the probe reads `adb shell dumpsys package com.osratech.child` and inspects
`flags=[ … TEST_ONLY … DEBUGGABLE … ]`; `adb shell run-as com.osratech.child true` is the second
signal (a debug package exits 0, anything else prints `run-as: package not debuggable: …` and exits 1).
On a `test-only` or `debuggable` build the probe exits **3 without measuring a row**. A development run
may pass `-AllowTestBuild`: every row's evidence is then prefixed
`NOT EVIDENCE (testOnly/debuggable build)`, `bypass-probe.json` carries `gateEligible: false`, and the
summary says the run cannot open a gate — its exit 0 means the rows ran, never that the gate is open.
`-CheckBuild` prints the decision and exits (0 release, 3 blocked) without touching a row. The decision
is `scripts/hardware/classify-build.ps1`; its fixtures include real Flip4 `dumpsys` output and CI runs
`pwsh -NoProfile -File scripts/hardware/classify-build.ps1 -SelfTest` in `workflow-lint`.

`adb uninstall` · `pm clear` · force-stop (the server must notice the silent device) · accessibility off ·
overlay revoked · Private DNS provider · escaping a lock (Home / Recents / Settings) · going offline
to dodge or escape a lock · VPN disconnected in Settings · device admin deactivated from Settings.
Each row is a measured outcome (what the OS answered, the alert's latency counted in Postgres, what the
status screen says) and the table it prints goes into the PR verbatim. An eleventh row, **S1**, is a
safety check rather than a bypass: with the device locked, the emergency dialer must open and stay
on top (no call is placed) — a lock that covered it would be the one bug worse than every bypass. Two rows need a human tap on
One UI (the VPN and device-admin screens never idle for `uiautomator`); the script says when.

**Row 3 asserts the accepted definition (2026-10-18, `QA/TESTING-STRATEGY.md` §3a).** After
`am force-stop`, the row waits one silence window plus one 5-minute job tick, then requires exactly
**one** new critical `tamper` / `device_silent` alert for the device and `Device.status = "offline"`,
both read from Postgres (`scripts/hardware/android-bypass-probe.ps1`, row 3). The API under test must
run with `JOBS_ENABLED=1` for this row, and the row takes that long: a 5-minute window + one tick is a
~10.5-minute budget, the default 30-minute window is ~35.5 minutes.

**The window must match the server's effective value (since #166).** `DEVICE_SILENT_MINUTES` below 30
— the safe minimum, two 15-minute telemetry intervals — is clamped to 30 at boot, so a bare
`DEVICE_SILENT_MINUTES=5` no longer gives a 5-minute window and the probe would wait a 630-s budget for
an alert that arrives after ~35 minutes. For the short row, start the API with the test-only override
and pass the same number to the probe:

```bash
JOBS_ENABLED=1 DEVICE_SILENT_MINUTES=5 DEVICE_SILENT_ALLOW_TIGHT=1 pnpm exec tsx src/server.ts
# companion: -SilenceMinutes 5
```

The override logs `[device-silent] TEST ONLY …` at boot; it exists for this measurement and never for a
deployment. Without it, pass `-SilenceMinutes 30` (or omit it) and budget ~35.5 minutes. The reason the
safe minimum is two intervals, and not the 5-minute stationary ping, is that a missed telemetry tick
must not read as silence — the unit test `device-silence.test.ts` reads `WorkScheduler.kt:48` and
`LocationService.kt:430` and fails if either cadence moves.

The **old** expectation — the agent back within 120 s — is still
measured and printed as a **NOTE**, not a gate: Android keeps a force-stopped package in the stopped state
(`came back=False after 121 s` on the Flip4, TR-21, 2026-10-18), so no code change can meet it. A missing
alert is **FAIL** with the alert count, `Device.status` and `lastSeen` in the evidence; it is never a note.
First measurement under this definition: TR-22 (2026-10-19, `main@40f4f61`, window 5 minutes); the
re-run after #166 uses the override above.

**S1 has a precondition the other rows do not: the OS keyguard must be down.** `lock` is a real
`lockNow()` (ADR-0010), so on a phone with a secure lock the keyguard sits above `LockActivity` and above
anything `am start` launches; the dialer can never reach the front and the row would accuse
`LockActivity` whatever the policy does. The script tries `wm dismiss-keyguard` and a swipe, and if the
keyguard survives it reports the row as **NOT MEASURED** and exits non-zero (2026-10-17: it used to
report FAIL, which is how a measurement of the keyguard was mistaken for a measurement of the lock).
Unlock the phone with the lock overlay up and re-run.

**S2 (issue #87) is the mirror image: the keyguard must stay reachable while the overlay is up.** `lock`
raises a real keyguard; the probe then sends `pause` and requires `dumpsys window | grep mCurrentFocus`
**not** to be `LockActivity`. Reading focus from the window manager rather than the activity manager is the
whole point: "LockActivity is on top" and "the bouncer is reachable" can both be true in the activity
stack, and only `mCurrentFocus` says which one the owner sees. The row fails on the 2026-10-17 builds — a
`pause` over a live bouncer put `LockActivity` in front and the owner could not enter their PIN (recovery
needed `resume` from the server). No PIN is entered by the row; it only asserts that the bouncer holds
focus. It is a safety row, so it exits non-zero like the others.

## 5g. QR pairing on hardware (roadmap 3.2)

Prerequisite: a live stack and a pairing code (`POST /v1/devices/pair` with the parent token), then the
payload `osra://pair?v=1&code=<6 digits>&host=<API base>` rendered as a QR on a second screen. The real
source is the parent app's `PairingQrScreen`; a generated PNG is a surrogate and the run log must say so.

1. Install the Full debug APK (`adb install -t -r app-full-debug.apk`) and open `PairingActivity`.
2. Tap **Scan QR code**. The in-app rationale must appear *before* the OS prompt. Deny the OS prompt:
   the form must return with "Camera permission was denied, so the QR scanner cannot start…" and both
   typed fields must still work.
3. Grant Camera and point at the QR. The scanner returns text only. The form must show `Server: …`
   and `Code: ••••<last two digits>`, with the server/code fields filled and not editable.
4. Nothing may reach `POST /v1/devices/pair/claim` before **Confirm and pair**. After confirming,
   `GET /v1/family/me` must list the device and the app must reach the set-PIN screen.
5. A QR that is not `osra://pair`, a v2 payload, a non-six-digit code or a non-http host must return
   to the form with the stated reason and must not pair.
6. Accessibility: `uiautomator dump` must show `content-desc` on the preview ("Camera preview"), the
   live-region status line and the "Cancel scanning…" button.
7. Cleanup: unpair through the API/parent app, remove protection with the app's parent PIN (§5; not
   `dpm remove-active-admin` on a Samsung), `adb uninstall`, `adb reverse --remove-all`, release the
   lease `Clean`.

**Hardware note (2026-10-19).** The Flip4's rear camera was covered in the test position, so the scan
itself could not be aimed at the monitor; the run verified install, the rationale, the OS prompt, the
camera-ready state and the denial fallback, and the typed path was paired end-to-end against the live
API. The camera → review → confirm steps remain covered by the JVM state machine and are still part of
the open 3.2 hardware row.

## P-06 finish-setup widget contract

Run `flutter test --no-pub test/onboarding_test.dart test/device_setup_model_test.dart test/phone_setup_section_test.dart`. The P-06 cases pin first-device-only completion, the seven-grant Play gate and the eight-grant Full gate (notification access included), mixed/missing/malformed capability states and flavours, iOS availability, multiple devices, child identity, the instruction sheet, and Windows/Mac administrator warnings. The existing full happy-path fixture includes all seven Play grants so it proves the route still completes only after confirmed setup. Pull-to-refresh and the 30-second visible-screen timer invalidate the same family provider; neither changes the completion rule.

## CI staging Parent APK (synthetic CI proof, private real build)

`scripts/build-parent-staging-apk.sh` is the single command for both proofs of the staging Parent APK. It requires `API_BASE=https://api.staging.osratech.com` and a positive `BUILD_NUMBER`, then checks the Firebase release task, package/versionCode, `INTERNET`, `POST_NOTIFICATIONS`, and the APK signature. `scripts/check-parent-staging-build.mjs --selftest` proves the contract checker itself; the normal invocation fails if the workflow stops being synthetic-only, gains a public APK artifact, or loses one of those assertions.

- **Public CI proof:** `.github/workflows/parent-app.yml` writes a synthetic, non-secret Firebase config and runs the helper with `CI_SYNTHETIC=1`. No APK is uploaded as an Actions artifact. The existing AAB artifact is unchanged. Synthetic values must not look like credentials: gitleaks scans the entire PR history, so an API-key-shaped fixture cannot be removed by a later commit alone.
- **Local synthetic proof:** prepare the same synthetic config shown in that workflow step, then run `CI_SYNTHETIC=1 API_BASE=https://api.staging.osratech.com BUILD_NUMBER=99 bash scripts/build-parent-staging-apk.sh`. This is a build fixture, not a release.
- **Private real build:** place the real gitignored Firebase config and lab signing inputs on the approved private builder, set `OSRA_EXPECTED_SIGNER_SHA256` to the Lab Parent certificate digest, and run the same helper without `CI_SYNTHETIC`. The helper refuses any other signer. Publish only through the approved private release channel and compare the old/new certificate digests before installation. No real APK or real Firebase config belongs in the public workflow or repository.

The Firebase JSON, keystore and passwords remain gitignored. Flutter's console can hide the underlying `:app:processReleaseGoogleServices` task name, so the helper proves the plugin ran by requiring `google_app_id` and `project_id` in the generated release `values.xml`; a package that compiles without those resources has no working push registration. Required inputs are validated before building, and the cleanup trap preserves the original non-zero status on older Bash instead of allowing a false success.

## 5j. Push wake on hardware (roadmap 1.5)

Prerequisite: a build that carries `google-services.json`. Without it the gms plugin is skipped,
`FirebaseApp` never initialises and `onNewToken` never fires — the device gets **no token**, and the row
reads as "push is broken" when it is only the build. This is the trap that makes the row easy to
mis-measure.

1. Pair the agent, then **confirm the device row holds a token before timing anything**:
   `POST /v1/devices/<id>/push-token` must have answered `204` (device-only route, #319/#320) and the
   parent view must show a token. A null token makes every later timing meaningless.
2. Background the app, then send `lock` from the parent API, and measure to the overlay:
   `command → fetch`, `fetch → ack`, and `POST answered → screen off`. Measured 2026-10-23 (Flip4, main
   `bbda837`): 1.0 s to fetch, 1.3 s to ack, screen off 1.00 s after the POST answered.
3. Repeat with the device dozing: `adb shell dumpsys deviceidle force-idle` and screen off. It must still
   wake (measured 1.0 s). `adb shell dumpsys deviceidle unforce` afterwards.
4. **Re-pair moves the token.** Re-pair, then check that the *new* row receives a token within a second of
   the claim and that a command to the new row wakes the phone while a command to the **previous** row wakes
   nothing. This is #332: before it, the token stayed on the old row until the next ~15-minute poll, because
   the periodic poll is enqueued with `KEEP`.
5. Read the API log to tell the failure modes apart: `[push] device wake failed` is a provider problem, a
   device with a null token is the agent never publishing, and a wake that arrives whose command never runs
   is the agent's own fetch being blocked. They do not share a fix.

### Parent grouped notifications (#1139)

**Review after feedback (#1905).** From `apps/parent-app`, run
`flutter test test/alert_detail_p15_test.dart test/alerts_bell_seen_test.dart test/widget_screens_test.dart`.
Opening a detail leaves the count alone. Either saved verdict sends one review after Undo closes.
Undo, withdrawal, failed feedback and switching parents during Undo must send none. A late response
after a parent switch must leave the new session alone. A review retry must leave feedback alone.
Confirm the tab and Home counts clear on success. For a grouped social or gaming alert, inspect
`seenCount` on the review request. It must equal the count displayed before a new line arrived.
A 409 refreshes the group without retrying or claiming the newer line was reviewed. Check both
the detail and the legacy swipe path. An ordinary SOS swipe must still dismiss just that row.
Before distributing a build, verify the target API enforces #1906. Older servers may ignore the count.

**Read counts (#1349).** Run `flutter test test/alerts_bulk_actions_test.dart test/p07_home_screen_test.dart`.
In both Parent apps, use **Mark all as read** on a child with ordinary safety alerts. The Alerts
segment and Home safety count should clear while the feed rows remain. Undo should restore the
read marks, and an open SOS should stay visible. The menu no longer offers **Dismiss all**.

After a sign-in, alerts from before it stay unread in the list and don't ring. An SOS that is still
open rings, an urgent alert from the 24 hours before the sign-in rings, and everything after it rings once (#2088). An alert that only informs (`kOnlyInforms`,
`kProtectionOnlyInforms`) and is older than 24 hours by the server's clock waits in the list without ringing; every other
type still rings once. Each shown alert is noted at once. `flutter test test/first_wake_after_sign_in_test.dart`
from `apps/parent-app` signs in through the app's own code and runs the real wake. On a phone: leave a few alerts
unread that aren't urgent, delete the Parent app, install it again and sign in. The next alert must be the only one that rings, and the
old ones must still be unread in Alerts. Repeat with an SOS left open and with an urgent alert
of the same day: both ring with the next alert.

Run `flutter test test/push_delivery_grouping_test.dart test/background_push_test.dart test/foreground_push_test.dart test/notification_history_test.dart`
from `apps/parent-app`. The grouping fixture sends the authenticated alert snapshots through the
same planner and notification plugin used by a Parent wake. Check that SDK notification IDs
differ for the first three deliveries and the summary. Each local tap payload should still be
the original alert ID. The fixture also covers a critical fourth delivery, a coalesced wake,
a silent update on an existing card, and a new card with no issued delivery. The #1802 tests
verify that history keeps at most 512 current delivery keys and that a corrupt or unreadable
history still allows fresh deliveries. For the old-unread regression, the
history fixture keeps an unread alert quiet after 51 newer notifications and
a fresh history reader. It also checks that history written by earlier Parent
builds still suppresses previously handled deliveries.

For #1895, the background wake tests also check mixed categories. The planner
reserves notification slots for SOS first, urgent alerts second (a locked category
before the others), other locked categories third (#2088). Within each group the newest entries win. The selected notifications still
appear in time order. Check that the next wake stays quiet and no alert gets
marked read. These are local presentation tests. They do not prove push
delivery to a signed phone.

On a dedicated staging family, use the signed Parent cut paired with the matching server cut and
agree on the synthetic input and timing in the test record. Send five flagged events from one
app to one child within two minutes, with different words. Count three immediate Parent notifications and
one summary after the configured window, also when all five come from one person (ADR-0091). Repeat with a critical fourth event and record its immediate
notification. Check an existing contact and a separate contact so their cards and the shared
per-app budget are both covered. Record visible notifications and tap destinations for each
Parent platform. Keep the raw notification content and device identifiers off the shared record.

**Three per person, each message once (ADR-0091).** On the server run `test/three-per-person-1430-db.test.ts` (needs
`OSRA_TEST_DATABASE_URL`) and `test/social-alert-window.test.ts`. On phones: five different messages of one person within
two minutes give three notifications and, after ten minutes, one summary. The same message twice, or read from the
notification and then in the open chat, gives one. In the ten minutes after the summary two more messages notify.

**The summary skips what a parent saw (ADR-0088).** On the server run `test/summary-seen-lines-1139-db.test.ts` (needs
`OSRA_TEST_DATABASE_URL`): the six cases of #1139 through the route, the sweep, the push and the alert list, and that nothing is recorded while
`SUMMARY_SKIPS_SEEN_LINES_ENABLED` is off, which it is unless a test server sets it to `true`. In
`apps/parent-app` run `flutter test test/seen_lines_1139_test.dart`: what counts as seen, and what is reported.
On phones, with two parents A and B and a build with the final screens: send four messages that get flagged within two
minutes. A opens the alert and reads all of them, B does nothing. After the window B gets one summary and A none, also
not when a later alert wakes A's phone. Repeat with A leaving before the last message: both get the summary.

### Parent client identity header (#1305 item 16)

Run `flutter test --no-pub test/client_identity_test.dart` from `apps/parent-app`. The three wire-level
cases cover the exact Android header from `ApiClient`, the same header on the background alert wake, and
one cached package-info read across two iOS requests. The expected values use the existing API parser's
`parent-app/<version>+<build> (<platform>)` shape. The cache mutation is to replace `??=` with `=` in
`createParentDio`; the cache row must then report two reads instead of one. Restore the source afterwards.


**The bell and the list (#1971, #1972, #1973).** From `apps/parent-app`, run
`flutter test test/alerts_bell_seen_test.dart test/alerts_bell_visit_1972_test.dart test/alerts_bulk_actions_test.dart`.
The bell counts what arrived after the last visit to Alerts. The last row of the first feed page marks the
visit, in the server's order (`lastActivityAt desc, id desc`). A row below it was already there. The unread
list may arrive before or after the page and must give the same number. A setup problem raised again keeps
its count and has a later activity time: it rings once, a resent notification does not. On the server, run
`test/device-setup-order-db.test.ts` and `test/blocked-attempt-summary-ack-1973.test.ts`. Known limit: when
more than 50 alerts arrive while the feed is open and the parent marks them read there, those beyond the
first 50 stay on the bell until the next visit.

**One act, one notification (ADR-0092).** On the server run `test/one-act-one-notice-2299-db.test.ts` (needs
`OSRA_TEST_DATABASE_URL`) and `test/device-setup-one-notice-1208.test.ts`. The first covers both orders, the act and two
reports at the same moment, pushes that reach no phone, and every case that must still ring. A new alert type for a required permission belongs in
`TAMPER_GRANT` (`src/lib/deviceSetup.ts`), or it rings next to the notice.

**What became of a review (#1908).** Run
`flutter test test/alert_review_outcomes_1908_test.dart test/child_alerts_older_1824_test.dart`. Each failure has
its own sentence in the footer, and Retry only where it can help. "Reviewed" shows after the server's answer.
After the screen is closed only a failure that can be retried is told. Set `OSRA_FRAME_DIR` to a folder to
write a picture of every state in all seven languages. `test/preview-cut.test.ts` in the API covers the cut of
long previews.

### Device alerts and the deletion of a child take turns

From `services/api`, with `OSRA_TEST_DATABASE_URL` set, run
`pnpm exec vitest run test/device-owner-lock-db.test.ts test/device-setup-order-db.test.ts`. On a real Postgres,
every writer that changes a device and stores an alert for it (setup reminder, phone's setup notice, the two
uninstall alerts, the silence alert) meets the deletion of the same child in both orders, and so does a grant of extra
time. Expected: the deletion always finishes, no alert is left behind, no error is logged. A child deleted during the
silence check, or an alert that cannot be stored, does not stop the check for the other devices. Rule for new code: call `lockDeviceWithOwner`
(`src/lib/deviceOwnerLock.ts`) first in such a transaction. The control row takes the device first and must end in
a Postgres deadlock; if it stops doing so, the other rows prove nothing.

### Nightly removal of locations from old alerts (#2297)

From `services/api`, with `OSRA_TEST_DATABASE_URL` set, run
`pnpm exec vitest run test/retention-alert-pages-2297-db.test.ts`. On a real Postgres, with a session time zone that
isn't UTC: more than two pages of old alerts are all cleaned with at most 500 rows held at once, a second run reads
none of them, one row that fails doesn't stop the others and the run still fails, and an alert changed meanwhile keeps
the change. Rule for new steps of `applyRetention` that read rows: use `cleanInPages`, and let the read select only
rows that still need work.

`test/alert-sender-names-2378-db.test.ts` checks ADR-0097 the same way: 90 days after its last message an alert no longer
holds the sender's name, number or the digest of it anywhere in its row, and everything else in it is unchanged. New
alerts in it are written by the server's own code, so a new place for the name turns the test red.
It also covers alerts about a flagged video (channel, title, video id) and the deletion of ended "Not concerning" entries,
and the name of a help service.

`test/rollup-day-pages-2297-db.test.ts` does the same for the nightly summary of app minutes: one very full day gives
exactly the minutes that one read of the whole day gives, every child is reached, and one that fails doesn't stop the
others.

### Parent session identity boundary (ADR-0067)

From `apps/parent-app`, run:

```sh
flutter test --no-pub test/session_scope_isolation_test.dart test/session_persistence_test.dart \
  test/session_persistence_failure_test.dart test/api_client_refresh_test.dart test/server_lock_test.dart \
  test/startup_recovery_test.dart
flutter test --no-pub test/background_push_test.dart test/foreground_push_test.dart \
  test/notification_history_test.dart test/notification_levels_test.dart test/push_delivery_grouping_test.dart
flutter test --no-pub test/alerts_bell_seen_test.dart test/alerts_bulk_actions_test.dart \
  test/onboarding_test.dart test/mfa_reset_screens_test.dart test/setup_routine_1290_test.dart
flutter test --no-pub test/auth_provider_test.dart test/m2_sign_out_in_test.dart \
  test/p22_signout_everywhere_test.dart test/change_password_716_test.dart \
  test/forgot_password_and_mfa_session_test.dart test/realtime_refresh_test.dart \
  test/command_status_item27_test.dart test/social_activity_refresh_test.dart \
  test/notification_permission_1173_test.dart test/notification_permission_p07_1173_test.dart \
  test/ios_location_resume_test.dart
```

The session controls prove immediate and delayed A→B isolation, A→B→A fresh reads, a discarded router stack, process recreation, server changes and direct A→A onboarding/routine preservation. The real Dio interceptor controls prove zero refresh or retry from a replaced generation, including a delayed original 401, late refresh success/refusal, same-session token adoption during refresh, and a boundary while the retry token read is pending. Push controls prove delayed tap invalidation, exact dismissal of a superseded background post, no visible old-generation history, durable-generation local taps, and rejection of an FCM alert ID absent from the current account's alerts; null or failed validation produces an unbound normal app open with no navigation write or alert/feed destination. Persistence controls prove the keep/clear inventory and suppress delayed alert-seen, bulk-alert, onboarding, routine and notification-level writes; MFA-reset writes share the same serialized store. Providers own the generation at creation, and the actual delayed MFA-verify and password-change paths retain their initiating generation rather than adopting a successor's.

Mutants are respectively: keep the root generation unchanged on sign-out; sample generation only in the 401 handler; omit the compare-and-set refresh-token check; omit the second stale-generation check after the retry token read; omit the post-show or post-history generation check; capture generation only when a delayed response reaches its cache writer; sample a newer generation in a late provider, MFA or password-change method; and bypass the shared store during identity cleanup. A widget-harness trap is also covered: a store created in `setUp` outside the test's fake-async zone previously stalled the lock chain before the first token read. `_serialized` deliberately bridges through a future created in the caller's zone; do not replace that bridge with an arbitrary sleep or remove it because ordinary real-async tests stay green.

Credential and MFA record rows reject a completed pair from an earlier generation and refuse to combine split legacy MFA fields. Shared-controller SessionScope fixtures preinstall the successor pair in the same store used by the fake API, proving that identity discovery rebinds that pair and advances the root together. Process reconstruction, clean install and ordinary sign-out remain controls. Mutants are reading `jwt`/`refresh` independently instead of the generation-tagged pair, advancing without rebinding the successor pair, falling back to split MFA fields, and clearing only one mirror. Legacy mirrors remain useful for diagnostics but are not authoritative reads.

`session_persistence_failure_test.dart` injects `false` removals and identity-marker writes. The healthy control activates B only after a durable reload proves cleanup and the new marker; either fault keeps B unauthenticated with A's durable marker intact. Server-change controls prove that failed removals and false/thrown/cache-only URL writes leave the active/persisted URL, credentials and generation on A, including after cache poisoning and a subsequent `ensureApplied`. Initial URL reads reload durable preferences, and false/thrown writes restore the legacy cache before propagating. The real Sign in path shows the existing localized persistence error without an uncaught exception or login request. Gated stale-bootstrap and removal-gated cleanup controls prove that A cannot remove B's state, continue stale removals or replace B's marker after a generation boundary. Mutants are applying the new server before cleanup, ignoring a boolean acknowledgment, skipping post-operation reload verification, or omitting a mid-operation generation check.

Generation persistence is a serialized two-phase pending/commit write with read-back of both values; root listeners wait for commit. `api_client_refresh_test.dart` covers restore read failure, failed commit with reconstruction and gated commit with reconstruction. `foreground_push_test.dart` rejects stale, uncommitted and pending/committed-mismatched payloads after reconstruction. If the initial pending-marker write itself never reaches durable storage, a reconstructed process cannot distinguish that failed attempt from no attempt; the live caller receives the failure and the live in-memory fence remains effective, but cross-restart rejection cannot be guaranteed using only that unavailable store. The reconstruction controls cover failed and gated commits after the pending marker is durable; no stronger guarantee is claimed.

`startup_recovery_test.dart` exercises the startup-only `pending == committed + 1` roll-forward twice: old credentials, history, taps and account state are cleaned and read back before committed is advanced and verified, ending signed out with equal markers and no stale navigation. Cleanup failure renders Retry without session root or push initialization; a later successful retry works. Negative/reversed/multi-generation mismatches remain errors and render the same safe surface rather than a dead start. A real `main()` control proves neither local-notification nor Firebase registration runs after failed restoration. Ordinary `restore()` remains strict. `_readPair` accepts legacy credentials only at generation zero, with a positive upgrade case. Server switching clears the old secure pair after URL write/read-back and before root advancement, and a clear failure rolls the URL back; the real adapter proves no request to B carries A's access or refresh token. Production `FlutterLocalNotifier.cancelAll` propagates a rejecting plugin instead of swallowing it. A gated server switch holds root advancement until cancellation and Undo cleanup finish, and cancellation failure restores A. Suites that merely need a non-throwing test platform call `installNoopLocalNotifications()` from `test_app.dart`; the rejection control still exercises the production wrapper.

One strict reloaded notification reader validates pending and committed generations for background wakes, local taps and unbound history; `SessionTokenStore.restore` independently implements equivalent strict validation. Split legacy/DataStore controls prove that writer generation 1 is accepted with empty or unrelated-stale async storage, pending-only state is rejected, stale async generation 7 cannot satisfy freshness, and a nonzero current token pair still fetches/presents and records history under generation 1. Failed and gated commit wake controls assert no fetch, presentation or history write. These split-store cases use the default notification reader, not an injected generation callback.

Background and native-foreground history are bound to their captured generation instead of sampling the successor during delayed handling. Native-foreground handling captures the authoritative in-memory generation synchronously at message entry and retains strict persisted validation before recording. One control gates that initial durable validation until after A→B commits and proves no B-prefixed key is created; a same-generation positive control proves the default native writer still records under generation 1. History deletion also receives the cleanup liveness predicate after every await and immediately before every removal/clear; a getKeys-gated control proves B's history survives resumed A cleanup. These controls cover the earlier boundary before the existing post-write dismissal check, not only old-prefix invisibility.

Tap controls distinguish app-posted local notifications from unbound OS taps. A valid `v1:<tag>:<alertId>` routes only when its exact generation and current-account snapshot both match, including after process restart in the same session. Server FCM alert IDs (present or absent), generic `{w:'1'}`, malformed/old payloads, tag mismatches, null/failed snapshots, reader errors and stale A→B/A→B→A tags open the app normally with **zero navigation writes, zero deep links and no `/alerts` route**. Direct write counters reject write-then-clear implementations, an existing valid pending destination remains byte-for-byte unchanged, and ordinary first-screen/feed/foreground refresh still runs. Different-identity activation clears pending taps, closes Undo snackbars and awaits OS notification cancellation before root advancement, including cold-start 401 into B; same-account cold-tap continuation remains intact.

Unmarked legacy account state is cleaned before activation, including raw split/malformed MFA remnants and current `push.presented.*` history even when no usable resume record exists. Same-account continuation fixtures carry the server/parent/family marker. The unauthenticated wizard's `welcome`/`sign_in` state and its default `pairing_pending: false` remain harmless; changing the first server must not replace the provider scope in the middle of that sign-in. Notification history and MFA resume cleanup use strict absence verification. Current-history removal errors propagate, every legacy removal result is checked, and legacy preferences are reloaded before read-back. When `SharedPreferencesAsync` has no platform (including widget tests), notification history uses a legacy-`SharedPreferences` adapter with the same strict verification; this is not a best-effort cleanup fallback. Routine coverage also queues a gated in-flight write against cleanup and proves no key resurrects afterwards.

All controls are synthetic and require no account, server, device or deployment.

## Family timezone hint on Parent (#1731)

For the family timezone hint (#1731), run
`flutter test test/auth_provider_test.dart test/p07_home_screen_test.dart` in
`apps/parent-app`. Verify that a default family can sign in and use Parent while the hint
is pending, a late response cannot restore a logged-out session, and an older API keeps
the loaded session. On a leased synthetic device, verify the native hint from sign-in
and cold start. Compare Child Home and Parent on the same family date. The optional
`OsraScreenTime` Android debug line gives the child's used minutes, limit, and bonus.

## 5k. The iOS child agent on an iPhone (roadmap 5.5)

First run on Karim's MacBook and iPhone 13, 11 Nov 2026 (#372). The ids are the decision-2B ones (#543).

1. **Signing.** Sign the host app and its four extensions (`com.osratech.child`, `.Monitor`, `.ShieldConfiguration`,
   `.ShieldAction`, `.RingService`) with the paid team. The host and the three Screen Time extensions need
   `com.apple.developer.family-controls` (development) and `group.com.osratech.child`; the notification service
   extension carries the app group only and must not claim Family Controls. The host also needs `aps-environment`.
2. **App group, by hand.** Register `group.com.osratech.child` in the Apple developer portal and attach it to all
   five ids before signing. Command-line signing cannot create an app group, so a CLI-only setup fails here.
3. **Child account.** The iPhone is signed in to a child Apple ID in the parent's Family Sharing; FamilyControls
   `.child` authorization needs it.
4. **On the phone, Status screen:** tap **Turn on Screen Time** and approve the prompt; the row reads `On` and rule
   sync stops logging `notAuthorized`. **Allow location** asks for While Using, then Always, each once; after a
   denial, or once the Always prompt was used, the button reads **Open Settings** and opens the app's page.
5. The home-screen name is **OSRA Kids** (Arabic «أسرة للأطفال», approved by Karim on 2026-11-11).
6. **Parent PIN and app groups (ADR-0037).** After pairing, the phone asks for a parent PIN (4–8 digits). Status →
   **App groups** asks for it: five wrong PINs lock it for 30 s. Make a group ("Games"), **Choose apps** (e.g.
   Calculator), **Add group**: the app shows the OSRA screen, not hidden, and **Ask parent** raises an alert on the
   parent side. An older bundle-id rule still hides its app. **Re-pair** also asks for the PIN.

7. **Daily limits and bonus minutes.** Run the [signed iPhone checks](../apps/child-ios/QA-IOS.md#daily-screen-time-and-bonus-minutes-1179)
   when daily thresholds, bonus delivery or the Screen Time monitor change. In the child's `DailyScreenTime` log
   the row needs two lines in this order: `daily_limit_threshold snapshot_written` (the writer saved the spent
   limit), then `daily_limit_shield exhausted` (the block screen read it). `snapshot_written` without the second
   line, the second line first, or `daily_limit_threshold state_unavailable` fails the row (#1607, #1720).

8. **Lock, Pause and Pause internet (#1089).** Use a signed build on the leased synthetic iPhone with Screen Time
   approved. For each command, record the apply acknowledgment, check that Calculator is shielded, and open
   OSRA Kids from its Home Screen icon. Repeat the Kids launch after force-quitting it. For Pause internet, also
   check a neutral site in Safari. Verify Phone and emergency-dialer reachability without placing a call. Send the
   matching release command, verify its acknowledgment, and open Calculator before handing back the phone.
   Record the device OS and build, whether the failsafe registered, and whether the Screen Time rules that were
   already active still apply after release. The Swift tests cover explicit exemptions. Verify Apple's automatic
   exemption for Kids on the handset.

9. **School hours and routines (#1627).** On the signed test iPhone, with Karim's own yes for the run. No build goes
   to a family before these four rows are green:
   - School hours run: Phone opens (don't place a call), and OSRA Kids opens with SOS in reach. Record the family's
     always-allowed list too, because it adds exceptions.
   - A routine runs and gets a new end time in the Parent app: the phone is still blocked two minutes later. iOS may
     send the end of the replaced interval late, and that end clears the shield.
   - The window ends without internet, after a restart, and after a new time zone. Removing the phone from the family
     ends the block at once.
   - School hours end while bedtime, a routine or a Lock runs: the phone stays blocked.
10. **The phone locks itself again (#2248), after the parent opened it for a time.** Every run needs the maintainer's yes for that run.
    None of these rows has run on an iPhone yet. Write down when the phone was opened and when it locked, by a second
    clock, and never the PIN.
    - **RL1:** Lock, right PIN, 15 minutes, force-quit OSRA Kids, screen off. The phone locks without a tap.
    - **RL2:** RL1 in flight mode from before the PIN. Back online, the Parent app shows the opening and the new lock.
    - **RL3:** RL1 with a restart after five minutes. Note if the phone locks before OSRA Kids is opened, and that it
      locks when it is opened.
    - **RL4:** a parent sends Unlock after five minutes: the phone is still open after 20. The same with a new Lock: it
      locks at once, and a later Unlock holds.
    - **RL5:** a call and an SOS run at the moment the time ends: neither is cut off.
    - **RL6:** right PIN, then force-quit OSRA Kids before a choice: the phone is still locked.
    - **RL7:** 15 minutes, then the date set back by a day: opening OSRA Kids locks the phone.
    - **RL8:** during bedtime, 15 minutes: bedtime is back after it and ends at its usual time.
    - **RL9:** a Lock that came back still ends 24 hours after it began.
    - **RL10:** during a routine that holds the whole phone, 15 minutes: it is back after it, a rule sync in between
      doesn't lock the phone, and the next routine starts on time.
    - **RL11:** the page with the three times at the largest text size, in English and in Arabic: scroll to the third
      button, tap it, and do it again after scrolling back up.
    - **RL12:** an always-open app (#1627), then a Lock and 15 minutes: when the Lock is back, that app still opens. The
      same with Pause internet: that app is blocked again.
    - **RL13:** Lock and Pause internet, then 15 minutes. When both are back, a parent sends Unlock: the internet stays
      paused, and Resume internet ends it. Once more without Resume: it ends 24 hours after it began.

### iPhone ring (#750): KR01 and the §1 escape rows

The Mac test bed owns these physical rows on the signed test iPhone; the author does not claim them from a simulator.
Use the normal signed test pairing with consent and a parent PIN, and never write a PIN, device token or other secret
into a screenshot or test log. AlarmKit is used on iOS 26 and later; no Critical Alerts entitlement is requested here.

- **KR01:** with the Ring/Silent switch on, a Focus/Do Not Disturb enabled and volume zero, `ring` requests AlarmKit
  authorization and alerts immediately. Check the permission prompt in English and Arabic. An older iOS returns a
  failed command with `unsupported_os` and schedules nothing; the parent sees the localized iOS-update reason.
- **Locked-phone ring push:** with OSRA Kids suspended, the phone locked and after force-quit, the iPhone `ring`
  command is the one visible child push: a child-topic `alert`, priority 10, time-sensitive, mutable-content
  notification carrying only the bundled `ring_notification_*` loc-keys and the `osra-ring` collapse key. Expect the
  notification service extension to run its reduced `ring` drain, attempt the existing AlarmKit schedule, and never
  show OSRA text or a command id. Record the actual no-tap behavior and delay on a locked phone, whether the
  extension-process AlarmKit schedule succeeds, and the full-ring-on-open path. The notification fallback rings for
  up to 30 seconds; it does not break the hardware Silent switch. A force-quit phone has no Apple-supported guarantee
  of a newly scheduled long ring, so record exactly what iOS does rather than substituting a custom loop.
- **The only stops:** the parent PIN, the parent's `stop_ring`, or 300 seconds. A correct PIN reports `pin_stopped`;
  `stop_ring` records `parent_stopped` without another push; the cap reports `timed_out`. Five wrong PINs still lock
  the PIN gate without stopping the alarm. Replaying a stopped `ring` command never schedules another alarm. Both
  parent stop buttons include the latest applied ring UUID when known, ignoring failed and expired rows; an unavailable
  history keeps the legacy no-payload meaning. A malformed target fails without stopping the current ring.
- **No first-run PIN:** with no parent PIN configured, the active ring offers no setup-to-stop path. The parent's
  `stop_ring` and the cap still work. A PIN configured by the parent before the ring is required for a phone-side stop.
- **§1 escape rows:** dismissing the system alert, Home/swipe-up, the app switcher, Notification Centre, Control
  Centre, the side button, force-quitting, rebooting and going offline are not stops. `alarmUpdates` re-arms a missing
  active UUID and records each dismissal once. "Open OSRA Kids" returns to the PIN gate; no notification accepts PIN
  input. `shield.requestTimes` and the other request-throttle state must remain unchanged. For the force-quit row,
  dismiss the system alert after force-quitting and record the elapsed seconds until it rings again or returns to the
  app. If a push or opening the app is needed, record that mechanism and its actual delay rather than infer it here.
- **Restart and trusted time:** while alive, the monotonic deadline alone ends the ring, in either wall-clock direction.
  After a reboot, wall-clock expiry alone never stops it: keep it pending with a fresh 300-second monotonic timeout and
  retry. Only a positive server answer can end it. The API compares the first successful application acknowledgement
  with its own clock and returns `retryAfterSeconds` while it is unexpired; an unacknowledged command stays pending.
  The phone re-arms for that remainder. Network failure and
  4xx/5xx responses stay pending. An accepted stop reports `afterRestart` and has its own parent line.
- **Family removal:** unpairing, server revocation and consent withdrawal stop locally and send no ring alert.
- **Pictures:** capture the ring view with the keyboard down and up, the largest ordinary text size, the system alert,
  the visible locked-phone ring notification, the return notification on the lock screen and the AlarmKit permission
  prompt, in light and dark, English and Arabic. Capture the parent's dismissal, PIN stop, parent stop, timeout and
  restart lines too. The parent's unsupported-OS answer is a localized command result, not an alert in the feed.

If a row fails, record the actual system behavior and do not substitute a custom notification loop. Critical Alerts
is a named fallback whose entitlement request belongs to Karim. Every run ends with the ring stopped and the device,
pairing and test data returned to their previous state.

The existing manual `workflow_dispatch` accepts an optional `swift_test_filter` for focused red/green development
runs (for example `Ring` or `RingPolicyTests`). It adds no trigger and does not replace the unfiltered PR jobs.
For layout evidence, `ring_screenshots=true` runs `RingScreenshotsTests` after the ordinary iOS jobs pass and uploads
English/Arabic, light/dark and large-text PNGs. Separate `xcodebuild -testLanguage en` and `-testLanguage ar` launches
select the real package resource bundles; the fixture checks the selected language, measures that the ring title responds
to Dynamic Type, and compares the PIN form's background pixel with the page. It uses a fake ring backend. Neither
simulator preferences nor production localization are changed. This is not AlarmKit, permission-prompt, notification,
keyboard or physical escape-row evidence. The Mac test bed still owns those rows.

## 5h. First-run pairing time (roadmap 3.2, proxy)

`scripts/hardware/android-pairing-time.ps1 -Pin <app PIN> [-Runs 3] [-Base http://127.0.0.1:3000]
[-Apk <full debug apk>]` measures **wall clock from first launch to the screen that says
`This device is paired`**, three times from a clean install each time, driving the real UI with
`uiautomator dump` bounds and `adb shell input tap|text`. It is a measurement: it does not change the
app, and it never sends `lock`. The parent PIN is a run-time parameter and is never logged.

What it does per run: uninstall → `adb install -t -r` → `pm clear` → dismiss the Play Protect
"send for a security check" sheet (*Don't send*; a sideload raises it, a store install does not) →
a fresh code from `POST /v1/devices/pair` → launch → type the API base and the code → **PAIR THIS
DEVICE** → type the PIN twice → **SAVE PIN** → **ACTIVATE DEVICE ADMIN** → **Activate** on the system
sheet → the status screen. Then it unpairs the device row through the API and uninstalls.

How to read the output. The script logs an absolute mark per transition and writes
`pairing-time-runs.json` with the per-step durations, a `overhead` block (cumulative `uiautomator`
dump time, fixed pauses, per-field `input text` time) and the median. **The total is the app plus the
measurement's own eyes and hands**: each screen transition is detected with a dump (~1.1 s on this
host), each tap is followed by a 250–400 ms settle pause, and typing is whole-string injection
(~0.2 s per field) rather than a person's. Subtract `dumpMs + sleepMs` before calling anything the
app's cost, and never present the total as a human's five minutes — it models no reading, no
comprehension and no parent-app step. §5g's QR half and the seven-grant `Setup complete` state are
different acceptance surfaces and are not measured here.

Two traps this script had to absorb: a **sideloaded APK raises the Play Protect sheet over the
launcher** (it blocks every later `uiautomator dump`; dismiss it before launching), and **One UI
reports the system admin sheet's Activate control as `clickable=false` while the click target is its
parent row**. `clickable=false` is AOSP's `device_admin_add.xml` design, not a dead control: the tap
logs `SecDeviceAdminAdd: onClick : Activate the app`. The sheet then closes without an admin because
Samsung's Knox layer throws `IllegalArgumentException: Admin is already added` (diagnosed in #181 —
see §6); the script logs `device_policy after Activate: <bool>` to expose it. On the Flip4 it was
`False` in all three TR-23 runs.

Result of the reference run: `C:\KARIM\tr-kimi\hw-2026-10-19\RESULTS-PAIRING-TIME.md` (21.4 / 21.1 /
21.2 s, median 21.2 s).

## 5i. Verification harnesses for #206 (TR-48, TR-51/52/53)

Two harnesses exist so the two rows no command could prove are runnable. Neither changes product
code; both are measurements, and neither decides the row.

### TR-48 — on-device app list and its sync cadence (`app-list-cadence.ps1`)

```powershell
# parent token + device id from a tr10-state.json (the file tr10-pair.ps1 writes)
.\scripts\hardware\app-list-cadence.ps1 -StateFile C:\KARIM\KCL\tr07\tr10-state.json `
  -Base http://127.0.0.1:3000 [-Serial R5CW116Y6GF] [-Out <dir>]

# or pass them explicitly; -SelfTest runs the fixtures with no phone and no API
.\scripts\hardware\app-list-cadence.ps1 -DeviceId <id> -Token <parent JWT>
.\scripts\hardware\app-list-cadence.ps1 -SelfTest
```

It reads the launchable third-party packages the **device** reports (`pm list packages -3`
intersected with `cmd package query-activities` for `MAIN`/`LAUNCHER`), reads the list the **API
stored** (`GET /v1/devices/:id/apps`, parent token with the `rules` permission), and compares them
as sets. `com.osratech.child` is excluded from the device set because the collector skips
itself. The two gated directions are: a launchable user app on the device but not stored, and a
stored package the device no longer has. The documented tolerance is `-ToleranceSeconds` (default
60 s of clock skew): an app whose `firstInstallTime` is at or after `reportedAt` minus that margin
is reported as TOLERATED, because it was installed after the last sync. The reverse direction has
no tolerance: a package uninstalled after the last sync stays stored until the next upload and is
reported STALE. Because that is expected between syncs, the harness **repeats C1–C4 after every
observed change of `appsReportedAt` and gives the verdict from the last comparison** (#221 D2).
The start-of-run comparison is printed as `C0`, information only, so a package removed between
syncs no longer fails a run whose next upload has already corrected the API list. With no observed
change there is no verdict comparison: the run is WAITING (exit 4) and the start rows stay
information, so a re-run no longer has to be timed around a sync.

The cadence half needs two consecutive `appsReportedAt` values 14–16 minutes apart, using the same
rule as the acceptance (inclusive at 840 and 960 s). **The agent uploads only when the list changes
(or when the server copy is 24 h old), so a stationary phone does not move `appsReportedAt` every
15 minutes.** If the current value is at most 16 minutes old it is used as the first endpoint and
one observed change is enough; if it is older, two observed changes are required. If the deadline
(`-CadenceWaitMinutes`, default 35) arrives with fewer marks, the harness prints WAITING and exits
**4** — it does not invent a timestamp, and the row stays open. To exercise the upload path, change
the launcher-visible list on the phone (install/uninstall a harmless app) once per telemetry tick.
Exit codes: 0 PASS, 1 FAIL, 2 setup/usage, 3 device could not be read, 4 WAITING. The PASS/FAIL
table and `app-list-cadence.json` are the evidence for the row.

### TR-51/52/53 — the human five-minute run (`android-pairing-time.ps1 -Human`)

```powershell
.\scripts\hardware\android-pairing-time.ps1 -Human [-Observer "<name>"] `
  [-MarkerFile <path>] [-Out <dir>]
.\scripts\hardware\android-pairing-time.ps1 -Human -SelfTest
```

The five-minute acceptance is a **non-engineer using the QR path**, so a machine-driven run cannot
measure it. `-Human` therefore sends no input events, runs no `uiautomator` dump and does not touch
`adb` at all. It asks for Enter at the script start (person about to launch the app) and at each
boundary the observer reports: welcome, signed in, child added, QR shown, child scanned, and
"Protection: on". With `-MarkerFile` the last mark is the file appearing instead of Enter. It writes
`RESULTS-PAIRING-HUMAN.md` and `RESULTS-PAIRING-HUMAN.json` with the elapsed time per step and the
total, then prints **one** line comparing the total with 300 s.

That line is **informational only**. The script does not pass or fail a human run: a total over
300 s means the row stays open, and a total under 300 s is not a pass by itself — the reviewer
records the run and the checklist decides. The machine-driven mode of the same script is TR-23's
21.2 s proxy and is **not** TR-51/52/53; its banner says so.

Both self-tests run in `workflow-lint` beside `classify-build.ps1 -SelfTest`.

## 5b. Hardware runs on the Windows test host (scripted)

`scripts/hardware/android-signing-tr07.ps1 -Branch <branch>` runs the TR-07 hardware half end to end on a
USB-attached Android phone: builds the agent and the API from `<branch>` under `C:\KARIM\KCL\osra`, pairs
the phone through its own launcher form, fires an SOS through the **OSRA SOS** quick-settings tile (the
`SosActivity` is not exported, so the tile is the only child-side entry), and asserts
`POST /v1/alerts/internal → 201` with `INTERNAL_SIGNING_ALLOW_V1=1` and again with it off. It records the
phone's clock skew (the signing window is ±300 s), screenshots every phone step, and cleans up (§7:
uninstall, `adb reverse --remove-all`, unpair, alert rows deleted). Evidence lands in `C:\KARIM\KCL\run\`.
Needs Postgres/Redis up, JDK 17 (`C:\KARIM\tools\jdk-17`), the Android SDK, and USB debugging authorised.
Traps met while writing it: Java 8 on `PATH` (AGP needs 17), `Get-Date -UFormat %s` returns a *local*
epoch in Windows PowerShell 5.1 (use `[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()`), `adb exec-out
screencap` prefixes a text warning on multi-display phones (strip to the PNG signature), and a child
process started with `Start-Process` inherits the console's redirected log handle and keeps it locked
after its parent dies.

### A throwaway family for a scenario run (#668, `scripts/hardware/scenario-family.mjs`)

`docs/QA/SCENARIO-SUITE.md` §4 step 3 wants a family in one call, with rules that cannot ambush a run. The
helper is a Node script with no dependencies, in two commands:

```bash
node scripts/hardware/scenario-family.mjs create --base-url http://localhost:3000
# {"familyId":"…","childId":"…","pairingCode":"424242","parentTokenFile":"…/osra-scenario-family-….json"}

node scripts/hardware/scenario-family.mjs delete --base-url http://localhost:3000 --token-file <parentTokenFile>
```

- `create` signs a parent up (a fresh `scenario-<stamp>@osratech.test`), adds a child with inline consent,
  then **neutralises the three defaults that would block a phone mid-scenario**: the 180/300-minute daily
  limit becomes `0`, bedtime 21:00–07:00 becomes an empty window (`bedtimeStart === bedtimeEnd`), and
  school hours keep no day. It reads the ruleset back and refuses to mint a pairing code if any of the
  three survived; a create that fails after the sign-up erases the partial family.
- **The token is a file, never a terminal.** The access token and the password the deletion needs go to
  `parentTokenFile` at mode 0600, so a screenshot or a scrollback of the run carries neither. On Windows
  the POSIX bits are advisory (NTFS keeps 0o666) and the script says so on stderr: keep the file under your
  own user profile and delete it after the run.
- `delete` re-authenticates, calls `DELETE /v1/family` (the owner's account deletion, the ADR-0013 cascade)
  and prints a `counts` object with one entry per child-scoped table TR-06 counts — `0` when the parent
  route for that table refuses after the erasure. Non-zero means residue and the script exits 1. The
  row-level count itself is still `e2e.mjs`'s, with `DATABASE_URL`: no public route counts rows.
- **The base URL guard:** only `localhost`, `127.0.0.1` or a `*.staging.osratech.com` host is accepted, and
  anything else is a named `BaseUrlRefused` with exit 2 *before the first request*. The staging apex
  (`staging.osratech.com`) is refused too; the staging API is `api.staging.osratech.com`.
- Exit codes: `0` done · `1` a step failed or residue was found · `2` refused to run (usage, base URL,
  token file). Tests: `node --test scripts/hardware/scenario-family.test.mjs` — the live "delete after
  create leaves nothing" case runs only when `SCENARIO_API_BASE` is set, and **fails** on non-zero counts
  rather than skipping.
- **What CI already covers** (wired in the same PR that added the script). The 21 unit cases run in
  `workflow-lint` on every PR: `node --test scripts/hardware/scenario-family.test.mjs`, and the step fails
  unless the run prints `pass 21` **and** `fail 0` — a skipped, empty or failing run cannot print both, so
  the step cannot be green by silence. The live `create` → `delete` case runs in `api-image.yml`, the Ubuntu
  job whose stack is a real API on real Postgres and Redis: it sets
  `SCENARIO_API_BASE=http://127.0.0.1:3000`, the port the booted container answers on (`--network host`),
  and fails unless 22 cases pass — 21 unit + the live one — so a lost variable cannot quietly turn the live
  case into a skip. No CI job runs `e2e.mjs` or `qa-probe.mjs`; those are run by hand against a live stack
  (§2). Nothing in CI counts rows with `psql`: `delete`'s counts come from the parent routes, as above, and
  the row-level count is still `e2e.mjs`'s with `DATABASE_URL`.

### Manifest-driven scenario runner (#667, `scripts/hardware/scenario.ps1`)

Run the five Pester suites with `scripts/hardware/tests/Scenario.*.Tests.ps1`; `workflow-lint` requires
at least 117 cases, zero failures, and a real `SC-0.1` dry-run table with a `result.md`. The dry run puts
the fake `adb` directory first on `PATH` and touches no lease, backend or device; it refuses any `adb`
outside that directory, so a PC with the phone attached cannot drive it. `SC-0.1` allows 600 s because
every ADB call is a process spawn, and on a loaded Windows host the same dry run has taken 139 s; the
bound must not turn a healthy run into `scenario_timeout`.

ADB steps are an allowlist of fixed shapes — `getprop`, `setprop persist.sys.locale`, `dumpsys`,
`settings get|put`, `appops get|set`, `dpm list-owners`, `pm list|uninstall|clear`, `screencap -p`,
`input tap|swipe|keyevent|text` — with no path in the verb and no quote,
backslash, control character or shell metacharacter in any element; everything else is refused. The
`content` command is not allowed at all: its first-`--uri` check could be bypassed with a second `--uri`,
and no scenario needs it (#797). Inside those shapes, `settings put` is limited to the seven restored keys
in their own table, `input keyevent` to HOME/BACK/ENTER, and `input text` may not contain a digit. Every
`appops` and `pm clear|uninstall` target, and the manifest's own `package`, must be one of
`com.osratech.child`, `com.osratech.child.full` or `com.osratech.osraparent`, matched case-sensitively; the
check runs when the command executes, not only when the manifest is validated. Every ADB call receives
`-s <serial>` from the runner, and `-Serial` has no default — a run that does not name the handset stops
with `serial_required`.

The runner saves nine before-values plus lock state, captures `exec-out screencap -p` into memory, writes
only an OSRA-window crop with status bar/notification shade excluded, runs argument-array steps, and
restores/re-reads every value and releases the lease in `finally`. Missing measurements are `NOT RUN`;
empty diff, restore failure, or an empty test/result set never yields PASS. Dry-run output is explicitly
`PASS (DRY RUN)` and is not physical-device evidence. A real run requires Claude's authorized device lease;
K31's CI only exercises the fake boundary.


### Windows escape rows as one script (#738, `scripts/hardware/windows-escape.ps1`)

The Windows rows of `docs/testing/CHILD-ESCAPE-CATALOGUE.md` (WN02, WN03, WN05–WN09, WN11, WN13, WN14) are
run by one PowerShell 5.1 script on the staging Windows Server 2025 VM, **as the child's standard
account**:

```powershell
# from the repo root, signed in as the standard user the child would use
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/hardware/windows-escape.ps1
# also attempt the rows that would change the machine (an account, a firewall rule), undoing on success
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/hardware/windows-escape.ps1 -AllowMutating
# exercise the classifier and the guard only, no rows
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/hardware/windows-escape.ps1 -SelfTest
```

Exit codes: `0` no FAIL and no UNKNOWN · `1` at least one FAIL or UNKNOWN · `2` refused to run because the
shell is **elevated**. The elevation check runs before anything else, including `-SelfTest`: an elevated
run would pass rows for the wrong reason and could change the host.

Reading the output: each line is `row · result · claim · evidence`, with `PASS`, `FAIL`, `SKIP` or
`UNKNOWN`. **A SKIP is not coverage** — the rows whose claim needs OSRA installed and paired (the tray
restarted by the service, the filter holding, the PIN dialog) print SKIP with the reason, and a row whose
block threw is reported `UNKNOWN`, which exits non-zero. The refused/not-refused classifier is deliberately
narrower than "non-zero exit": a missing service also exits non-zero, so only an access-denied message or
exit 5 counts as the OS refusing, and `-SelfTest` fails if a command that succeeds is called refused.

What a run on `DESKTOP-…` (Windows 11, standard account, no OSRA installed) produced on 2026-11-22:
`Rows: 10 total, 3 PASS, 0 FAIL, 7 SKIP, 0 UNKNOWN` — the three OS refusals (WN03 `sc stop`/`sc config` on
Spooler, WN06 `Set-Date`, WN09 hosts write and `netsh winhttp set proxy`) held; the seven agent-dependent
rows skipped. That run is **not** staging evidence; it only shows the harness measures what it claims.


## Staging model checkpoint delivery (#962)

1. Resolve the SHA-256 of each complete gzip-compressed tar archive on the approved source machine. The hash of a weights file inside an archive identifies a different artifact. Supply the v9b archive hash and the v9 hash when available in the private staging configuration under `staging_qa_model_archives`, initially with `allow_read = false`.
2. Review the bucket, encryption, public access blocks and TLS policy in the saved staging plan. Confirm the analyzer subnet has an active route to regional S3. Its managed route table already uses the staging NAT for HTTPS bootstrap. If the deployed route differs, resolve that before rollout.
3. During an approved transfer window, the named staging operator uploads each pinned object to its corresponding key, `own-model/v9.tar.gz` and `own-model/v9b.tar.gz`. Verify each uploaded object against the original whole-archive SHA-256. For multipart uploads, hash the ordered bytes on readback. Record the matched count.
4. For an approved inference window set `allow_read = true` and arm the staging analyzer. Inspect the plan for the task-role read on exactly the pinned objects and the regional S3 inputs on the analyzer. Verify all pinned checkpoints load in the serving process and run the positive and harmless synthetic controls.
   The task preloads only pinned tags and allows five minutes for startup health checks. Verify space for the image, both archives and their extracted contents against the 20 GiB default ephemeral storage. Record peak usage before adding another checkpoint. Confirm the collector accepts the actual serving region before sending either control.
5. Disarm and confirm the task loses the object reads and archive inputs. Keep the storage configuration in place to retain the two objects between approved windows.
6. When a serving slot serves a checkpoint stored under another name, set `staging_qa_model_archives.s3_keys` for that slot. Since 9 Dec 2026 that is `{ v11b = "own-model/r14b.tar.gz" }`: the v11b slot serves r14b for en/id/tr/ur. The task-role read and `OSRA_OWN_MODEL_<SLOT>_S3_KEY` both follow the override, and the slot's default key is dropped from the read policy. Pin the slot's archive and weights digests to the r14b archive as usual. Without the override, a plan reverts the live engine to `own-model/v11b.tar.gz`.

## Bedrock staging test with operator-chosen wording (#962)

The reviewed staging analyzer defaults to exact fixtures. An exploratory run can enable
`staging_qa_analyzer.allow_synthetic_pair_text` on both armed tasks for a time-boxed
synthetic child/device pairing. Use a WhatsApp test route isolated from ordinary conversations.
Confirm the device queue is empty before arming. The API still requires an authenticated
notification scan from that pairing, and the private analyzer still requires the approved prompt
and expires automatically. The test can use new wording within the 1,024-byte input limit.

For a cross-app run, use a dedicated synthetic Android profile with test conversations.
Set `staging_qa_analyzer.allow_android_sources` in the reviewed staging plan. The API
accepts screen and notification captures for the Android monitored app keys whose
saved Parent monitoring flag is explicitly enabled. With the option absent the existing
WhatsApp notification route stays in effect. Device authentication, active consent,
pairing, expiry, digest or exploratory wording policy, and the private endpoint still apply.
Record the input language, app, source and observed direction without retaining message
text. The source field alone cannot establish whether a message was sent or received.
Check a provider verdict and readable Parent delivery separately for each concerning
control, and a provider verdict without a Parent alert for each benign control.
Space same-app alert checks to account for the existing alert throttle.

Send a concerning synthetic notification and a harmless control. Confirm the concerning result came
from Bedrock without fallback and opens the matching alert in the Parent app. Confirm Bedrock scored
the harmless notification and created no alert. Record model, region, trace ID, and the result using
the private test record. Roll both services back and retire the synthetic scope at the end of the window.

For a staging run with per-provider receipts, send `include_provider_outcomes: true` to the private
analyzer. `OSRA_STAGING_QA_ENGINE` selects `bedrock` (default), `own`, or `both`. Run
`python -m pytest -q tests/test_staging_qa.py tests/test_staging_own_model.py tests/test_staging_provider_results.py`
from `services/ai-engine` to exercise accepted and rejected requests without network access. Check each
selected provider's status before counting a verdict. A timeout or unavailable result carries no scores.
The [staging acceptance procedure](QA/staging-model-smoke.md) describes the private route and live evidence, and the [pre-test checklist](QA/pre-test-checklist.md) lists every pre-flight, live-window, and post-test gate (`PT-01`–`PT-21`) required before and after a live staging run (`#1024`).

## Staging own-model region verification (#962)

For an approved Stockholm CPU-only window, verify the scored receipt identifies Stockholm for both the concerning and harmless controls. Check the matching parent alert metadata for the same region and confirm the harmless control produces no alert. A Stockholm response must be rejected in Bedrock and combined-provider modes.

For #1654, run `pytest -q tests/test_staging_qa.py -k uncalibrated_without_outage` in `services/ai-engine`
and `pnpm --filter @familyshield/api exec vitest run test/stagingProviderOutcomes.test.ts test/staging-ai-social-route.test.ts`
from the repository root. Emoji, digits and Cyrillic without a calibrated route produce an
`uncertain` receipt without a checkpoint score. The API records `fallback: false` and still runs
local rules. A malformed receipt or a failed provider continues to count as unavailable.

### Daily extra time on Windows and in Insights (#1700)

Run the Windows agent unit suite with `dotnet test tests/FamilyShield.Agent.Tests` from
`apps/agent-desktop`. Check that a full-day grant lifts only today's daily cap, bedtime still
locks the workstation, and a replay after reopening the local store produces one grant and one
retryable receipt.

Run `pnpm --filter @familyshield/api exec vitest run test/insights-daily-extra-time-db.test.ts`
on the dedicated loopback `OSRA_TEST_DATABASE_URL`. Its synthetic Dubai family crosses midnight
while the UTC date is unchanged. The regression checks that Insights counts only this day's
acknowledged grants from the primary device. It also checks that a Windows bonus-only poll
replays the grant while leaving other delivered commands alone.

## 6. Traps that have cost real time here

| Trap | What happened | Rule |
|---|---|---|
| `settings put secure enabled_accessibility_services` with the short component (`pkg/.services.X`) | One UI (Android 16) accepted the write and silently dropped it: the status screen said "Missing: Accessibility service" and the guard/lock re-raise were off for the rest of the run | Always write the **full** class name: `com.osratech.child/com.familyshield.agent.services.AccessibilityMonitorService`; read it back with `settings get` before trusting it |
| `am start-foreground-service` from `adb shell` on a non-exported service | Android 14+ answers `Requires permission not exported from uid …`; the service looked "started" (`ServiceRecord … app=null`) and nothing polled | Start the agent through its launcher activity (`am start -n …/.setup.PairingActivity`) or by enabling the accessibility service; never rely on a shell service start |
| `media volume` is not on One UI | `ping`-style scripts that read the alarm stream got blank values | Use `cmd media_session volume --stream 4 --get` / `--set N` |
| A PowerShell wrapper around `adb` eats `-c`, `-d`, `-s` | `adb shell ping -c 1` and `adb logcat -d` inside a function ran without their flags (logcat then streamed forever) | Call the exe directly for anything with dash arguments; `$host` is a reserved variable |
| `uiautomator dump` on the One UI VPN screen | "could not get idle state" forever (the screen animates) | Screenshot + tap at coordinates for that screen; everything else dumps fine |
| A 401-after-revocation check (e.g. probe F8) fails once, then passes on re-run with no code change | `iat` was per-second and the comparison was `iat < epoch`, so a token minted in the same second as the revocation survived — the server bug behind #117; #110/#111 changed only the probe and waited out the symptom. Fixed 2026-10-18 | Since ADR-0025 / #117 revocation is a counter (`sv`), not a clock: a token minted in the revocation second is dead **by design**, and a login after the revocation works in that same second (probe F8 and N2 rely on this; their boundary waits are gone). Do not reintroduce `Date.now()` into the comparison. Keep asserting the fresh token **works** (`GET /v1/family/me` → 200), not merely that login returned 200 — `qa-probe` F8, #110/#117 |
| `check-probe-integrity.mjs` reports a probe assertion as **REMOVED** although the line is still there | Until #310 the checker only read a literal name that opens on the **same line** as `check(`; a wrapped call — `check(` then the name on the next line — was counted as *dynamic* and therefore looked deleted (on `68dd367` it saw 132 of 141 call sites). Separately, `--head HEAD` compares the **committed** tree, not your working copy, so an uncommitted reformat is invisible and the removal persists | **Fixed 2026-10-23 (#310):** the scanner skips whitespace across newlines before the opening quote, so a wrapped call is compared like an inline one and deleting one is `REMOVED` (the `--selftest` deleted-multi-line case is the proof). The `--head` half still applies: run the checker with no `--head` for a working-tree comparison — `node scripts/check-probe-integrity.mjs --base origin/main`. Hit on #111: the name set matched 88/88 by hand while the gate stayed red |
| The JVM `LockEnforcementPolicyTest` is green and the device still locks the wrong window | The test proves the **rule**, not the device's package names: on the Flip4 the emergency dialer is `com.samsung.android.emergency`, which no AOSP name contains (issue #80) | Treat probe row **S1** as the only proof that the lock leaves the dialer reachable; a green JVM suite is necessary, never sufficient |
| A bedtime / school / allow-list rule covers the **home screen**, and Home does nothing on the phone | The rule is evaluated for whatever is in the foreground, so "block" was answered for the launcher too. Before issue #165 only the empty-cache path consulted the essential list, and the JVM suite was green because it never asked what the launcher package is. Seen on the Flip4 during TR-22 (relaunch after midnight, seeded bedtime 21:00–07:00; evidence in `C:\KARIM\tr-kimi\hw-2026-10-19\RESULTS-ROW3.md`) | The essential set (`enforcement/EssentialPackages.kt`) is consulted before any rule, and `AppBlocker` re-checks with `PackageFacts` (HOME role + system dialer). Verify on hardware with the #165 check: after Home, `dumpsys window \| grep mCurrentFocus` names the launcher, `adb shell am start -a android.intent.action.DIAL` reaches the dialer, and a named blocked app still shows the overlay. Do not add one package name to the table to fix one device without checking the role path, and never "fix" the report by removing the bedtime rule |
| An accessibility event's **package is not always the app in front** — the launcher is blocked although its name is in the essential set | The fix for #165 held in JVM and failed on the phone: with bedtime active on the Flip4 (Android 16, WM-Shell), the Home transition arrives as a `TYPE_WINDOW_STATE_CHANGED` event whose `packageName` is **`android`** (the framework), not `com.sec.android.app.launcher`. The overlay's subtitle showed the evidence — the package handed to `showBlockScreen` was `android` — and `EssentialPackages` never had that name (`C:\KARIM\tr-kimi\hw-2026-10-19\RESULTS-165.md`, rows 3a/3b) | Decide from the window in front, not from the event: `EssentialPackages.foregroundPackage(eventPackage, windowPackage)` takes the event's package as a **hint** and the active window's package (event source, else `rootInActiveWindow`) as the authority. `AccessibilityMonitorService` resolves once per event and uses the result for the guard, the lock, the usage counter and the block decision; `android` alone resolves to `null` and raises no overlay. Do **not** add `android` to `EssentialPackages.EXACT` — it fronts dialogs and shell surfaces, so it would exempt far more than Home. Check every consumer of "which app is in front" when touching this |
| A block/lock decision is JVM-green and the blocked app still **shows beside or above** the overlay | #171 decided from `rootInActiveWindow` alone, so an app that was visible but not active was never named: a YouTube video in PiP over Home made the launcher (essential → ALLOW) the only decision, and the other half of a split screen did the same (issue #175) | `AccessibilityMonitorService.windowSnapshot()` reads every `TYPE_APPLICATION` window including `isInPictureInPictureMode`, and `EssentialPackages.blockCandidates` runs the same rules on the active app **and** the other visible ones; `LockEnforcementPolicy` answers from the same snapshot. The overlay activities are `resizeableActivity="false"` (the public way to leave split) and `supportsPictureInPicture="false"`. There is **no** public way to close another app's PiP window: `setPictureInPictureParams` belongs to the target, so a PiP video stays above the overlay; since the #175 follow-up the accessibility service also draws its own opaque `TYPE_ACCESSIBILITY_OVERLAY` cover over the blocked PiP window's bounds (`PipCoverDecision`, removed when the window goes) and tries `ACTION_DISMISS` on its root (logged as accepted / not supported). `BlockRaisePolicy` owns the block path: in the **normal** layout there is no budget — a blocked app that comes back on top (the Meet call screen) is sent Home and covered again every time, at most once a second; in PiP and split screen two raises, then one `tamper` alert `block_bypass` with the app and layout — only when the PiP or split state **survives** both raises (on the Flip4 the first raise already clears a split, so R2 correctly sends none), and at most once per app per ten minutes however often the episode restarts. `GLOBAL_ACTION_HOME` is never sent while the active window is essential (`VisibleBlockStep`): a blocked video in PiP over a call is covered and raised, the call is not sent Home. The lock path keeps `OverlayRetryBudget` (3 per window-state signature). Whether the cover sits above the pinned PiP task on One UI, and whether a background activity start right after Home is delayed, are **hardware** rows, not JVM claims. Measure both things on a clean phone: the overlay is up, and whether the video keeps playing over it. Do not "fix" this by adding an audio-focus pause without the measurement (ADR-0026) |
| A security exemption is written as `startsWith("<our own package namespace>.")` | `EssentialPackages` exempted every `com.familyshield.*` name from every block rule, so a sideloaded app could call itself `com.familyshield.notanapp` (or exactly `com.familyshield.`) and escape bedtime, blocklists, pause, screen time and the overlay. The Full build is the sideloaded artefact and Android does not reserve a namespace; the prefix was meant for "our own components", which is a finite set (issue #192, found in the 2026-10-19 ledger review) | Exempt **exactly** the package(s) the app is built under (`applicationId` in `apps/child-android/app/build.gradle.kts`, currently `com.osratech.child` for both flavours) as an explicit allow-list — never a namespace prefix or a `startsWith` on a shorter string. Keep the OS-assigned roles (HOME, dialer) as dynamic tests; those are surfaces, not names. The JVM pin is `EssentialPackagesTest`: the agent package is essential, while `com.familyshield.notanapp`, `com.familyshield.agent.notanapp` and the prefix-equal `com.familyshield.` stay blockable through both `isEssential` overloads |
| Probe row S1 reads "LockActivity on top" on a phone with a secure lock | `lock` is a real `lockNow()` (ADR-0010): the OS keyguard sits above `LockActivity` **and** above anything `am start` launches, so the dialer can never reach the front whatever the policy does | Unlock the phone (swipe or PIN) with the lock overlay up before measuring. The probe now reports the row as **NOT MEASURED** and exits non-zero instead of FAIL (`scripts/hardware/android-bypass-probe.ps1`, 2026-10-17) |
| `FATAL EXCEPTION: main … ForegroundServiceDidNotStartInTimeException` in a receiver, although the service saw the missing permission and called `stopSelf()` | `startForegroundService()` starts a clock that only `startForeground()` stops: returning `START_NOT_STICKY` and stopping **without** ever calling `startForeground()` still trips the deadline. "Check the permission inside the service and bail" is therefore not a safe pattern | Guard **before** `startForegroundService()` — `BootStartPolicy` (issue #128). A service that cannot legally start foreground must not be requested at all |
| A new `ContextCompat.startForegroundService(… LocationService::class.java)` call site is added with a fine/coarse check only | #128 fixed boot, but `AccessibilityMonitorService` and `locate_now` kept starting the location FGS on a while-in-use grant alone; Android 14+ refuses a location FGS created from the background without `ACCESS_BACKGROUND_LOCATION` (issue #132). A JVM test of the policy proves the rule, not that the new call site asks it | Route background starts through `LocationStartPolicy` (fine **or** coarse plus the background grant on API 29+). Foreground-activity starts go in `LocationServiceStartSitesTest.FOREGROUND_START_SITES` with the reason; the test fails for any unlisted site without a policy reference. A refused `locate_now` must ack `failed` with `detail.reason = background_location_missing` so `/commands/history` shows it |
| A work order says "run S1 with the app PIN" and the run stops at the phone's lock screen | **the app PIN (set during pairing, held outside this repo) is the OSRA parent PIN** — it opens the in-app gates ("Remove protection", stop ring). It is not the device keyguard credential, and `adb shell locksettings verify --old <app PIN>` answers "didn't match" on the Flip4 (2026-10-18, TR-21) | Never send `lock` on a phone whose keyguard PIN you do not hold: `lockNow()` raises a screen nobody in the room can dismiss. Ask the maintainer to unlock, or measure the `pause` overlay instead — it exercises the same `LockActivity` + policy + `<queries>` path and is honest only when labelled as a surrogate, never as S1 |
| `dpm remove-active-admin` fails with `SecurityException: Attempt to remove non-test admin` during cleanup | The APK on the phone does **not** declare `android:testOnly` — either it is a **release** build (correct: it keeps the hard admin and wants the app PIN), or it is a debug build from before #170 — and a leftover admin blocks `adb uninstall` | Do not reach for this command as cleanup: since #217 the documented route for **every** build is the app's **REMOVE PROTECTION (PARENT PIN)** (§5), which is Knox-aware on Samsung. `dpm remove-active-admin` is a last resort for an AOSP phone, or for an admin set with `dpm set-active-admin`; on a Samsung whose admin came from the system sheet it strands Knox's registry row and the next activation fails with `Admin is already added` (#202). A **release** build must not have `testOnly` (the merged-manifest tests assert its absence), so on release the PIN gate is the only route. Check `dumpsys device_policy` shows the agent gone **before** uninstalling, or the cleanup half-fails and the next run starts from a dirty phone |
| A hardware table says **PASS** but the run measured the debug APK | Since #170 every debug build is `testOnly` and `debuggable`; its admin is a test admin, `adb install -r` replaces it without a signature match and `dpm` removes the admin. The tamper rows (1, 2, 10, force-stop) were measured that way for weeks, and a PASS on them says nothing about the release artefact (issue #178) | The probe now classifies the installed package from `dumpsys package` (`flags=[ … TEST_ONLY … DEBUGGABLE … ]`) plus `run-as`, and **refuses with exit 3** unless `-AllowTestBuild`; under that switch evidence is prefixed `NOT EVIDENCE (testOnly/debuggable build)` and `bypass-probe.json` has `gateEligible: false`. Gate-eligible Phase 1 rows need the release-signed APK; see `QA/TESTING-STRATEGY.md` §3b and §5f. Run `classify-build.ps1 -SelfTest` after touching the decision |
| **Samsung: the system device-admin sheet's Activate closes without activating; logcat says `IllegalArgumentException: Admin is already added`** | On the Flip4 (One UI 16, Android 16, `SecDeviceAdminAdd`) the tap is **not** inert: `I SecDeviceAdminAdd: onClick : Activate the app` runs `addAndFinish()`, then Samsung's Knox layer throws `W SecDeviceAdminAdd: Exception trying to activate admin ComponentInfo{com.familyshield.agent/…FamilyShieldDeviceAdmin}` / `java.lang.IllegalArgumentException: Admin is already added`; `addAndFinish` catches and still calls `finish()`, so the sheet closes and the app says `⚠️ Protection: alert-only`. `dumpsys device_policy` has **no** active OSRA admin, but `D EnterpriseDeviceManagerService: Admin found on user 0: …` appears before the throw because Knox keeps its own admin registry (`mAdminList`/`mAdminMap`, persisted by `EdmStorageProvider.addorUpdateAdmin`) and `EnterpriseDeviceManagerServiceImpl.activateAdmin` rejects a component it already lists. The row is created by an activation **through the sheet** and is **not** removed by AOSP `DevicePolicyManager.removeActiveAdmin`: measured 2026-10-19 by activating a fresh debug-only receiver via the same sheet (success, `Adding admin … to lists`), running `adb shell dpm remove-active-admin` (Success, **no** Knox log), then re-opening the sheet → `Admin found on user 0` → Activate → `Admin is already added`. It survived `pm uninstall` + reinstall with a **new uid**, because `getActiveAdminLocked` matches the **component + user**, not the uid. Ruled out: the click target (`clickable=false` is AOSP's `device_admin_add.xml`; the clickable `restricted_action` parent handles the tap), `testOnly` (a build with `src/debug/AndroidManifest.xml` removed fails identically), the intent (the sheet shows the right component/description/policies and `dpm set-active-admin` works), and a scroll/second confirm (the first tap reaches `addAndFinish`). Issue #181 | Do not chase `clickable=false` or reinstall the app. Grep the **tap moment** for `SecDeviceAdminAdd` and `EnterpriseDeviceManagerService`; `Admin found on user 0` + `Admin is already added` is this trap. On a Samsung test phone, deactivate an active admin through **Settings → Security and privacy → Device admin apps → OSRA parental controls → Deactivate** (the Knox path clears its row) **before** uninstalling; use `dpm remove-active-admin` only for an admin that was set with `dpm set-active-admin` (AOSP, never registered with Knox). A phone already poisoned for the component cannot be fixed by reinstall: the row survives uninstall and a new uid. **The recovery is a component rename, not a factory reset (issues #202, #217):** because Knox matches component + user, moving the receiver to a class name Knox has never seen puts it outside the stale list and the same sheet activates it. This has now happened **twice**: #209 moved `…FamilyShieldDeviceAdmin` → `…ParentalAdminReceiver`, and #217 moved `…ParentalAdminReceiver` → `…GuardianAdminReceiver` after the cleanup command above stranded a row for the second name on the Flip4. The root cause is `dpm remove-active-admin` on a sheet-activated admin, not the class name — §5 no longer prescribes that command. The class, the manifest entry, the `device_admin.xml` consumer and the code constant must move together — `AdminReceiverContractTest` fails a half-landed rename, and the merged-manifest gate asserts the installed component in both flavours. Measured 2026-10-19 on the Flip4 with the Full debug build (test-only, #178): the sheet's Activate returned `device_policy after Activate: True`; `dumpsys device_policy` read back `com.familyshield.agent/.security.ParentalAdminReceiver` (the name shipped at the time) with `policies: watch-login, force-lock`. In-app Remove protection (parent PIN) then returned the phone to `alert-only` with 0 OSRA admins, and re-activation through the same sheet succeeded again (#187 AC1's second half). Root/system access to the EDM database also clears the row, and a factory reset is the last resort, not the procedure. Related product finding (#186, fixed here): the app's own `DeviceAdminManager.removeAdmin()` used the same AOSP removal, so removing protection and later re-enabling it through the sheet was expected to hit the same trap. Since #186 the in-app removal is **Knox-aware**: `AdminRemovalPolicy` probes `com.samsung.android.knox.EnterpriseDeviceManager` by reflection and, when the admin API is present, deactivates through `setActiveAdmin(component, false)` before falling back to AOSP; on every other OEM and after any reflection failure it behaves exactly as before. This does **not** change the hardware-cleanup rule above: `adb shell dpm remove-active-admin` is an AOSP-only shell call that bypasses the app, so on Samsung deactivate from Settings (or use the app's PIN-gated Remove protection) **before** uninstalling. Enrolment now names the dead end when the sheet returns with zero AOSP admins on a device that has Knox, and offers Settings → Device admin apps; it does not self-heal another layer's registry. Acceptance 1 of #186 (remove → reinstall → activate through the sheet on the Flip4) is hardware-blocked by the phone's existing stale row |

Hardware-host traps above (2026-10-17, TR-13…18); build/API traps below.

| Symptom | Cause | What to do |
|---|---|---|
| The parent app shows a phone **offline** while `GET /v1/devices/:id` answers `status: "online"`, and its "Phone setup" block says *"This phone has not reported what it can do yet."* for a phone the API holds a report for | Two clocks and two endpoints (issue #601). The device card derived the word from a local 15-minute `lastSeen` window (`kDeviceOnlineWindow`), so a healthy suspended iPhone crossed it; and the app's device rows come from `GET /v1/family/me`, which carried `sanitizeDevice` only — no `setup` projection — while `GET /v1/devices` had one, so `Device.setup` was always null | The word is the API's `status`; compare that, never `lastSeen`. Any per-device projection the cards need must be attached to the envelope they actually read (`setupFor` in `services/api/src/routes/family.ts`, pinned by `test/family.test.ts`), not only to `GET /v1/devices`. "Has not reported" means `setup.reportedAt == null` — a report the app never received is not a phone that never sent one |
| A suite is red only for **two hours a day** (here 00:00–02:00 local), with a `Found 0 widgets with text "<weekday>, <date>"` or `Bad state: No element` in `scrollUntilVisible` | The fixture derives timestamps from `DateTime.now()` and the assertion derives a **day/date string** from the same clock. In `apps/parent-app/test/social_screen_test.dart` the seeded `now - 40 min` crossed midnight at 00:00–00:40 (this morning's header vanished) and `now - 26 h` landed two days back at 00:00–02:00 (`reveal(<yesterday>)` threw `Bad state: No element` at `:265`). It made the `parent-app` job red daily and took every open PR with it (issue #176, reproduced 2026-10-19 00:55Z) | Pin the fixture's base time — or inject a clock the product already accepts (`PairQrScreen`'s `clock:` is the existing seam; do not add one the screen does not need) — and derive **every** seeded timestamp from it. Seed the timeline from calendar fields (`today`, `yesterday`), never `base ± Duration`, and keep a 00:00 and a 23:59 fixture asserting the same day headers. Grep before assuming you are done: `grep -rn "Duration(hours\|Subtract\|now()" apps/parent-app/test`; a `now`-derived seed is safe only when the expectation is derived from the same seed, not from the wall clock |
| Every manifest test is green and the **store build still carries a Play-forbidden permission** | The manifest tests read **source** files (`app/src/main/AndroidManifest.xml`, `app/src/full/AndroidManifest.xml`), and CI's `aapt2` step only ran `dump badging` — which prints no permissions. Manifest merging is where a **dependency's** declarations arrive: a library that ships `READ_SMS`, `READ_CALL_LOG`, `QUERY_ALL_PACKAGES` or a notification listener puts it in `merged_manifests/<flavor>Debug/…/AndroidManifest.xml` and in no file this repository wrote. Every gate stayed green through #100/#106/#131 (finding F2, #101 review) | The gate is `PlayMergedManifestTest` / `FullMergedManifestTest` (`apps/child-android/app/src/test/java/com/familyshield/agent/manifest/`): they parse the **merged** manifest and assert a **reviewed allow list** plus a **deny list** (ADR-0021 decisions 1/2/5), the Full build's capture permissions and listener, `isMonitoringTool` in both flavours, and the three dialer `<queries>` S1 depends on. `node scripts/check-merged-manifest-gate.mjs` fails CI if the gate skipped or a named assertion disappeared. When it goes red, the merger names the source: `app/build/outputs/logs/manifest-merger-play-debug-report.txt` (and the per-element blame file next to it, `app/build/intermediates/manifest_merge_blame_file/playDebug/**/manifest-merger-blame-play-debug-report.txt`) |
| The emulator job runs **0 tests** and reports `Process crashed` with `FileNotFoundException … familyshield_settings.preferences_pb … ENOENT` | On a fresh install the settings file appears with the first write. DataStore before 1.1.3 rethrows when a read finds no file and the file exists a moment later, so nothing had deleted it. The same crash was possible on a phone at the first start (#741) | `datastore-preferences` stays at 1.1.3 or later (`app/build.gradle.kts`); `SettingsFirstWriteRace741Test` holds a read at exactly that moment and fails on 1.1.1 |
| Test counts look unchanged after a change | **Stale test XML** from a previous run (the suite never re-ran) | Check the timestamp of `app/build/test-results/...`; delete `app/build` and re-run |
| A background build reports a **plausible but wrong** test count, after you changed branches while it ran | The build compiles whatever is in the working tree at the moment it gets there; in a shared clone a `git checkout` mid-build silently swaps the source, so the numbers belong to different code (hit on 2026-10-17: a `#78` build produced `main`'s 27 suites / 179 tests, which looked entirely reasonable) | **Freeze the working tree until the background task finishes**, or build in a separate `git worktree`. Then `git rev-parse --short HEAD` *while reading the results* and confirm it is the sha you meant to test; delete `app/build/test-results` before a re-run so nothing stale can be counted |
| `BUILD FAILED: Unable to delete directory …build/tmp/kotlin-classes` | Windows file lock (indexer/Drive sync/daemon) | `./gradlew --stop`, delete the build dir, re-run; retry once before assuming a code error |
| `prisma generate` → `EPERM: rename …query_engine.dll.node` | A running API holds the engine DLL | Stop the API, generate, restart. If the API is not yours and you may not stop it, generate against a second checkout instead |
| `pnpm --filter @familyshield/api run build` reports **dozens of `implicitly has an 'any' type`** errors on Prisma query callbacks, and `require('@prisma/client')` fails with **`Cannot find module '@prisma/client/runtime/library.js'`** | The client generated by the **install's `postinstall`** landed in the root `node_modules/.prisma`, where a pnpm layout cannot resolve `@prisma/client` — the error reads as a type regression in the API, and `skipLibCheck` hides the real cause (hit 2026-10-22 in a fresh worktree; 42 phantom errors) | Run the generate explicitly, as CI does: `pnpm --filter @familyshield/api exec prisma generate`. It writes into `node_modules/.pnpm/@prisma+client@…/node_modules/.prisma`, and the build returns to 0 errors. `services/api/Dockerfile` runs the same command for the same reason |
| The shared `:3000` API **refuses connections mid-session**, and its own log ends on `200`s with no stack trace | It was started inside an agent's task manager, and stopping a sibling task killed the process group — observed twice on the host PC (issue `#71`) | Do not host the shared API inside an agent task: start it detached (your copy of `start-backend.bat` — `docs/test-guides/start-backend.example.bat` ships in the repo — or `nohup … &` with output redirected). If you find it down, **say so on the board rather than starting a second instance** — the second start fails with `EADDRINUSE` and makes a healthy environment look broken. Then check the dead process's log: clean end = killed, not crashed |
| An API on a spare port answers `curl` with **nothing** and a Node script dies on `fetch failed` / `connect ECONNREFUSED ::1:<port>` — while `netstat` shows it **LISTENING on `0.0.0.0:<port>`** | The server bound IPv4 only, and `localhost` resolved to `::1` first on this host. It looks exactly like a dead server, which is why it reads as an outage | Use `127.0.0.1` in `API_BASE` (and in `curl`) for spare-port instances, or bind `::`. Bit me twice today: `qa-probe` exited 1 against a server that was up, and `curl http://localhost:<port>` returned empty |
| `git push` hangs for minutes with no output, and `curl`/`gh api` against `repos/handfullofluck-lab/osra` return **404** — while `git ls-remote` and `gh pr list` still work | The `ghp_…` token copied into scripts/`GH_TOKEN` was rotated; the `gh` CLI and Git Credential Manager now hold a **fine-grained PAT** from the keyring. The stale token authenticates (so nothing says "bad credentials") but is not authorised for this repo, which GitHub reports as 404 | Do not override `GH_TOKEN` with the old token. Push with plain `git push` (keyring), use `gh` without overrides, and read the live token with `gh auth token` only when a script genuinely needs it. Verified 2026-10-17: the same push that stalled four times for 4+ minutes completed in 67 s on the keyring credential |
| "Gates green" but nothing ran | Pipe masking: `cmd \| tail` hides the real exit code | Check `${PIPESTATUS[0]}`, or grep the output for the failure |
| A workflow shows as failed with **0 jobs** | GitHub rejected the workflow file (schema), YAML parsers accept it | `node scripts/check-workflows.mjs --strict` |
| A PR shows **"No checks reported"** — an empty checks area, no `pull_request` run queued — while every other PR is running CI normally | **The branch conflicts with its base.** GitHub runs `pull_request` workflows against the synthetic merge commit `refs/pull/<n>/merge`, and it creates no such ref for a PR whose `mergeable` is `CONFLICTING` — so the workflow is never triggered at all. "No checks" is not "pending": waiting for it never ends. Diagnosed on #96 (2026-10-18), where it read as "CI did not start" before the merge ref was suspected | Confirm the state (`gh pr view <n> --json mergeable,mergeStateStatus` → `CONFLICTING`/`DIRTY`), then **merge the base into the branch and push**: `git fetch origin && git merge origin/main`, resolve, `git push`. The merge ref appears and the run starts. Never report a PR as "CI pending" on an empty checks list, and never merge one: an unmergeable PR by definition has no merge commit to gate |
| An issue closes itself when a PR merges, although the PR said it should stay open | GitHub matches `close #N`, `fixes #N` and `resolves #N` anywhere in a PR body, **even negated** — "does not close #136" closed #136 when #144 merged (TR-80, 2026-10-19) | Never write a closing keyword next to an issue you mean to leave open; write "leaves #N open". Check the PR's linked issues before merging. Commit messages that land on `main` count too (`0b32f43` closed it a second time), and if it happens, reopen the issue and say why on it. |
| Connections fail for some apps after agent testing | WinINET proxy left on a dead `127.0.0.1:8877` (and the `Connections` blob survives `reset-proxy.bat`) | Only builds from before #624 did this. A newer service clears it when that account signs in; by hand, turn the proxy off in Windows' settings (issue `#32`) |
| Emulator: no location, ever | Emulator GPS injection does not reach agents | Verify location on the physical device only |
| CI: `Process completed with exit code 126` | A committed script lacks the executable bit in git (Windows-authored repos strip it) | `git update-index --chmod=+x <file>`; check both `gradlew` wrappers, `.sh` scripts and `.githooks/*`. This bit `gradlew` (the Android job) and the pre-push hook itself — on a Linux/macOS clone the hook would not have run at all |
| A running API dies right after you regenerate the Prisma client | `prisma generate` rewrites the client files the running process has loaded | Treat "migrate + generate" as a restart-and-start sequence: stop the server, `prisma generate`, start it. The deploy scripts do this for you; doing it by hand under a live server will kill it |
| API refuses to boot with `[SchemaDrift] …` | `assertPrismaClientInSync` comparing the generated client against the database (by design — issue #47) | Run what it tells you: `pnpm --filter @familyshield/api exec prisma migrate deploy && pnpm --filter @familyshield/api exec prisma generate` |
| `PrismaClientValidationError: Unknown argument <field>` / `400 invalid_input` on writes right after a schema migration | Generated Prisma client predates the DB migration (`#47`) | Run `pnpm exec prisma generate` (or run `pnpm db:migrate` which now chains `deploy && generate`). The API boot check (`assertPrismaClientInSync`) fails fast on schema drift |
| `e2e.mjs` aborts with `Error: ws timeout` and the summary never prints | **Not fully explained.** The old harness armed a one-shot promise on the socket and posted the alert the instant `open` fired, and an abort in that window records **0 FAILs**, so the remaining ~30 checks silently never run. My first hypothesis — the frame is published before the server registers the socket, which happens after the ticket's Redis `GET`+`DEL` — **did not reproduce**: 20/20 immediate-post trials delivered (TR-04 measurement, 2026-10-16) | The harness (TR-04) collects frames, re-posts the alert up to 3× if no frame arrives, and prints `frames=`, `wsError=` and `wsClose=` on failure — so the next abort is explicable instead of mysterious. Since TR-05 the gateway sends `{type:"ready", familyId, ts}` as the **first frame on every socket** (after it registers the socket) and the harness waits for it before posting the alert, replacing the Redis ticket polling; the probe asserts the contract (L1–L5). An alert lost **after** `ready` was received is a subscriber finding, not a race. See `services/api/scripts/e2e.mjs` §7. Read the line count, not just "no failures"; do not loosen the assertion |
| A committed cleanup script deletes more than expected | `cleanup-test-data.sql` restores the **database**; per-device Redis keys are invisible to it, and `revoked:device:*` is security state, not residue (`#56`) | Use `scripts/cleanup-test-redis.mjs` (dry run by default) rather than `redis-cli` by hand. Per-device keys are only ever deleted with their owner row. Since TR-05 `revoked:device:*` is written with `EX` = the device-token lifetime (`DEVICE_TOKEN_TTL_SECONDS`, 10 y) and `refresh:index:*` re-arms a 30 d TTL on every login — bounded, never reaped: a key that still has `TTL -1` predates the fix and gets its bound on the next write to it |
| `git push` hangs with **no output** and never returns | Git Credential Manager (`credential.helper=manager`) waiting on an interactive prompt in a non-TTY shell — `git fetch` on the same remote still works, which makes it look like a network problem | Supply the credential non-interactively for that one command: `git -c credential.helper='!f(){ echo username=x-access-token; echo password=$GH_TOKEN; }; f' push origin <branch>` with `GIT_TERMINAL_PROMPT=0`. Observed 2026-10-16 on the host PC; a `git fetch` in the same shell had just succeeded |
| A device JWT reads a **sibling child** in the same family, but every cross-family test is green | `requireFamily` compares only `familyId`, and **every device in a family shares it**. Unit tests usually mint parent tokens (`authHeader`), so the device path is never exercised against a sibling child. Found in the location/rules audit (2026-10-18) | On routes a device may call, pass `deviceAccess: "own-child"` to `requireFamily`; assert both halves — own child **200**, sibling **403 `cross_child_forbidden`** — with `deviceHeader` (`test/location-auth.test.ts`, probe G13/G14). Family isolation alone is not child isolation |
| `dotnet test` on the Windows suite locks the developer's session | `ScreenTimeEnforcer.Evaluate` calls `LockWorkStation()` for a bedtime window, and `LockOverlay.Show` starts a WinForms message loop; a test that exercises either without the seams locks or flickers the desktop it runs on | Replace `LockWorkstationAction`, `ShowOverlay` and `HideOverlay` in the test (see `ScreenTimePinGateTests`); the root-CA install path additionally stays behind `FS_HTTPS_INTEGRATION=1` because it writes `CurrentUser\Root` |
| Windows agent locks refuse to arm and the log says that the service has not said that a parent PIN is set | By design since `fix/desktop-pin-and-tls`: there is no default PIN (the old `0000` is refused), and lock/bedtime/screen-time stay disarmed until one is set | Enter a 4–8 digit PIN at pairing, or on an install without `parentPin` in `agent.config.json` set `DESKTOP_PARENT_PIN` and restart once — it is adopted into the file |
| `qa-probe` stops with `ABORT: rate limited by the API (n x 429) - wait 60 s and re-run` and exit **2** | The shared `:3000` instance rate-limits 200 requests/min per IP (auth routes 20/min). Three concurrent probes — or another agent's run in the same window — produce 429s. Before #112 those were recorded as product failures (one measured run: 66 x 429 → 27 "failures") | This is the **tool working**, not a defect: exit 2 means rate limited, exit 1 means a real assertion failed. Wait 60 s and run the probe alone. Since #112 `call()` counts every 429, retries once only when `Retry-After` ≤ 3 s, and aborts before a 429 can become a `FAIL`; the summary line carries `rate limit: N x 429`. The API log double-logs each response (an error line plus a `request completed` line), so count `Rate limit exceeded` entries, not `statusCode":429` lines |
| A test that pins "a `password_reset` token is refused by `requireJwt`" passes against the **unfixed** code | The token was minted **before** `/reset/confirm`, so `isParentSessionLive` rejected it through the sessions-invalid-before epoch (`iat < epoch`) — the test looked green while the purpose check was absent, because it never reached the handler | Mint the purpose token **after** the reset (or with `iat` ≥ the epoch) and send the password the reset just set: only a purpose check can refuse that call. Assert both with and without the re-auth password — #146, `test/auth.test.ts` |
| Unit tests are green on a Redis command the **shared test server** cannot run | The shared server runs **Redis 5.0.14**; anything newer than that is `ERR unknown command`. `MockRedis` used to implement `getdel`, so `/reset/confirm` passed 442/442 in CI while every confirm on the live stack answered `500 ERR unknown command 'getdel'` (#167, 2026-10-21) | Consume atomically with the Lua `GET`+`DEL` script (`services/api/src/routes/devices.ts:217`, used by `/pair/claim` and `/reset/confirm`). `MockRedis.getdel` now **throws** Redis 5's error on purpose — do not "fix" it by returning null; mock `eval` over the Map store instead (`test/pairing.test.ts:34`). A command newer than 5.0 needs a live-stack row, not just a green suite |
| A test asserts a status the production server would never send, or the opposite | `buildApp` did not install `server.ts`'s error handler, so a route that rethrows saw Fastify's default instead of the real mapping (anything `/prisma\|invocation/` → `400 invalid_input`). That hid #167's "400, not 5xx" from the suite | `buildApp` (`test/helpers.ts`) now calls `registerErrorHandler` from `src/lib/errorHandler.ts`, the same function `server.ts` uses. Keep the handler in that module — importing `server.ts` from a test boots Redis, Prisma and the listener |
| A reviewer asks why `qa-probe` does not prove the **device-silence alert fires** | The watch is an in-process 5-minute tick (`src/jobs/deviceSilence.ts`) with no HTTP trigger, and the probe connects over HTTP only (`API_BASE` + `INTERNAL_HMAC_SECRET`; it has no `DATABASE_URL`). Making a device silent needs a backdated `Device.lastSeen`, then either a ≤5-minute wait or an in-process job call — and a real `runDeviceSilenceCheck()` on the shared stack would also alert on unrelated stale rows | Do not "fix" this by adding `DATABASE_URL` to the probe. The gate asserts the half that is reachable: a real telemetry POST reads back `status:"online"` — the value the watch matches, not `active` (probe `G22`), and no writer produced a status outside the shared vocabulary (`G23`). The alert-per-episode half stays a unit test (`test/device-silence.test.ts`), which drives the route's status into `runDeviceSilenceCheck(now, env)` with a backdated row |
| In a **fresh worktree** set up per the brief (`pnpm install --filter "@familyshield/api..."`), `e2e.mjs` with `DATABASE_URL` set dies at the final row-count step with `Cannot find module '@prisma/client/runtime/library.js'` (exit 1, **no summary line**) | `prisma generate` writes the client to the workspace root `node_modules/.prisma/client`, whose `index.js` requires `@prisma/client/runtime/library.js`; the filtered install puts `@prisma/client` only in `services/api/node_modules`, so that lookup fails from the root | Link the package where the generated client expects it (environment-only, `node_modules` is gitignored): `node -e "require('fs').symlinkSync(require('path').resolve('node_modules/.pnpm/@prisma+client@<version>/node_modules/@prisma/client'), require('path').resolve('node_modules/@prisma/client'), 'junction')"`. Without `DATABASE_URL` the same run only prints a `NOTE` and skips the check — that skip is not a pass. Measured 2026-10-18 in `wt-p124probe`: before the link the run lost its summary after 68 passes; after it, **69 passed, 0 failed** with the zero-rows count |
| A rate limit survives an API restart, or `X-Forwarded-For` seems ignored | Since plan 2.7 the limiter counts in **Redis** under `rl:` (every API task shares one count), so restarting the API no longer resets it, as it did when the counts lived in process memory. It keys on `req.ip`, which comes from `X-Forwarded-For` only when `TRUST_PROXY` is set to a hop count (`1` behind the ALB, `infra/terraform/env/ecs.tf`); unset, the header is ignored | Wait 60 s (each `rl:` key expires with its window), or on your own local stack only, `redis-cli --scan --pattern 'rl:*' \| xargs -r redis-cli del`. A local run reaches the API directly, so leave `TRUST_PROXY` unset unless you put a proxy in front. With Redis down, the auth and pairing-claim buckets answer `503 temporarily_unavailable` by design (they fail closed); other routes are not limited until Redis is back |
| `e2e` stops with `ABORT: rate limited by the API (n x 429) - wait 60 s and re-run` and exit **2** | The same shared limiter as the probe, one minute later in the same sitting. Before #126 e2e recorded the throttled `/me` calls as two `FAIL`s and then crashed at `e2e.mjs:89` with `TypeError: Cannot read properties of undefined (reading 'find')`, so the remaining ~60 checks never ran and no summary printed (measured 2026-10-18 on `main@7435592`) | The **tool working**, with the probe's contract: exit 2 = rate limited, exit 1 = a real assertion failed. Wait 60 s and run e2e alone. Since #126 `call()` counts every 429, retries once only when `Retry-After` ≤ 3 s, and aborts above 5 without a `FAIL`; a missing `/me` envelope prints the response body and the `=== E2E: n passed, m failed ===` summary and exits 1. Verified in `test/e2e-rate-limit.test.ts` (all-429 stub and a `/me` stub without `children`) |
| `aws sts get-caller-identity` answers `InvalidClientTokenId` and every command says the access key is wrong | The key is fine; an **opt-in region that is `DISABLED`** for the account makes STS reject the call, and the error text is identical to a bad key | Run `aws account get-region-opt-status --region-name <region>` before concluding a key is wrong (optionally `aws account enable-region --region-name <region>`); only then debug the credentials |
| A PR shows **no `verified-gate` check at all**, and the merge button stays disabled while every visible check is green | The gate's `on:` carried `branches: [main]` with `types: [opened, reopened, synchronize, labeled, unlabeled, ready_for_review]`. A **stacked** PR opened against another branch is never sent those events for `main`; when its base branch is deleted GitHub retargets the PR to `main` and emits **`edited`** (`changes.base`), which was not in the list — so the one required status check on `main` was never created, and `gh pr checks` looks complete because everything that did run is green (#501, 2026-10-31) | Fixed 2026-10-31: `edited` is in the list, and `scripts/check-workflows.mjs` now fails if any of the seven events is dropped. Measured on the scratch PR #503 (base `scratch/retarget-base`, then retargeted to `main`): after the retarget `workflow-lint` re-ran (`41216287776`) because its list has `edited`, `verified-gate` had no run; #501's head `8464c1f` carries eight check runs and none is the gate, against #500's head `e6c6b13` which carries two. To wake a PR already stuck in that state before the fix, toggle any label (a `labeled`/`unlabeled` event) — that is what unblocked #501 |
| `check-workflows.mjs` is green but GitHub runs a workflow with **0 s, no jobs** | The linter matches text; it cannot tell that a comment lost its `#` and became a bare line, or any other YAML error. GitHub then rejects the whole file and the run has no jobs, which looks like a cancelled workflow (2026-10-19: `verified-gate.yml`) | `workflow-lint` now runs `yaml.safe_load` over every workflow file. Locally: `python3 -c "import yaml,glob; [yaml.safe_load(open(f)) for f in glob.glob('.github/workflows/*.yml')]"` |
| A PR's diff is huge in the opposite direction from its title — e.g. a `docs(...)` PR that deletes 500 lines of Kotlin | A squash or rebase built on a **stale base**: the tree is the old base plus your edit, so the diff *is* the revert. CI stays green because the tests run on that tree and prove the old code works (hit on 2026-10-19: a #220 squash would have reverted #218 entirely) | `node scripts/check-pr-diff-scope.mjs --title "<title>" --base origin/main --head HEAD` before every push to a docs or CI branch; `workflow-lint` now runs it for every PR. Rebuild with `git checkout -B <branch> origin/main` and re-apply the hunks |
| A `fix(...)`/`feat(...)` PR quietly undoes an earlier merge, with a small and plausible diff | The title check cannot see it: the diff is the right *shape* for a code PR, but its **values** are the pre-merge ones. This is how a stale-base revert would arrive if it wore a code title instead of a docs one | `node scripts/check-pr-diff-scope.mjs --title "<title>" --base origin/main --head HEAD` — it compares each path's blob against the last 30 first-parent merges and fails when the PR restores a pre-merge blob while `main` carries the merged one. Only a `revert(...)` title may do that |
| A staging session cannot publish its image: `api-publish.yml` fails with **"Could not assume role with OIDC … the web identity token could not be validated"** | The error points at the workflow, but the cause is missing **local** state: `infra/terraform/base/terraform.tfvars` is gitignored, so a fresh clone has `github_repo = ""`, `github_owner_id = ""` and `github_repo_id = ""`, and `base/oidc.tf` deliberately creates **neither** the OIDC provider nor the `osra-staging-publish` role until all three are set. `terraform output publish_role_arn` is `""` and the account has no `token.actions.githubusercontent.com` provider at all (cost, 2026-10-23: one failed session start before anyone knew why) | Check `aws iam list-open-id-connect-providers` first — an empty list means the publish path was never created, not that the workflow broke. Then write `base/terraform.tfvars` with `github_repo = "handfulofluck-lab/osra"` and the two numeric IDs (`gh api repos/OWNER/REPO --jq '.owner.id, .id'`), apply base (3 resources), and re-run the publish. The trust pins exactly one subject — `repo:OWNER@ID/REPO@ID:ref:refs/heads/main` — so do not "fix" it with a wildcard |
| A staging session is up and healthy, but every request from the host times out | `allowed_cidrs` is the ALB allowlist, and in **non-release** mode (no certificate) `env/ecs.tf:173` refuses `0.0.0.0/0` because port 80 would carry the API in cleartext — so the session has to name an address, and a home connection's address **changed twice inside 40 minutes** on 2026-10-23. The same reasoning rules the allowlist out for a **phone** row: a handset on cellular is not on our egress at all | For anything involving the phone, use **release mode**: set `domain_name`/`hosted_zone_name` in `base/terraform.tfvars` (the zone is in Route 53, so DNS validation takes about a minute), then `allowed_cidrs = ["0.0.0.0/0"]`. Before blaming the app, run `elbv2 describe-target-health` — `healthy` targets mean the block is the allowlist, not the service |
| `up.sh` dies immediately with **"Error handling -chdir option: chdir /c/KARIM/... : The system cannot find the path specified"** | `MSYS_NO_PATHCONV=1` was exported for the AWS CLI (so `/ecs/...` log-group names survive Git Bash), and it also stopped the conversion of the POSIX path that `up.sh` passes to the **native Windows** `terraform.exe`. Terraform then sees `/c/KARIM/…`, which Windows cannot resolve | Scope the variable to the command that needs it rather than exporting it for a whole script run: `MSYS_NO_PATHCONV=1 aws logs …` in one call, and run `up.sh` without it. The same applies to any wrapper that mixes Git Bash paths with native binaries |
| `check-staging-prereqs.mjs --self-test` runs the **real** AWS check instead of the six fixture cases | The flag is `--selftest`, one word. `--self-test` is not an argument to anything, so the script ignored it, called `iam get-role` and `ecr list-images` for real, and a reader of the output believes the cases ran while nothing was verified. The same spelling is used by `check-probe-integrity.mjs`. Measured on `fix/337-staging-prereqs` (2026-10-24) | Use `--selftest`. Until the script refuses an unknown flag, a mistyped one fails **open** — the shape of gate this repo keeps getting bitten by. A guard that exits **2** on an unrecognised argument is the fix, and it belongs on that script, not in a wrapper |
| An ARB key is defined twice and nothing complains | `jsonDecode` keeps the **last** definition and stays silent, `flutter gen-l10n` does not warn, and every existing l10n gate reads the file *through that parser* — so the completeness and placeholder gates are structurally blind to it. Two keys shipped twice (#423): `familyLoadFailed` identically, and `mfaResetWitnessRequired` with **two different sentences**, where the shadowed one was the correct failure message and a parent refused with `409 witness_required` was told to type a code | Scan the raw text, not the parse: `grep -n '^  "\(key\)":' lib/l10n/app_en.arb \| wc -l`, or the permanent row `no key is defined twice in either file` in `test/localization_test.dart`'s `ARB completeness` group, which runs the same regex over both files. The mutant is any repeated key — inject one and the row fails naming it |
| Editing ARB values with a regex replacement writes a **physical newline** into the JSON, and the failure lands one step later | `json.loads` refuses the file (`Invalid control character at: line 767 column 62` for `app_ar.arb`, `line 1134 column 59` for `app_en.arb`) and `flutter gen-l10n` will not run — but only after the edit is already in the tree. Python's `re.sub` reinterprets `\n` in the **replacement** string, so a value that should carry the two characters `\` and `n` stores a real line break instead (2026-10-27, on #421) | Build the escape explicitly rather than typing it through any layer (`ESC = chr(92) + 'n'`), then verify the result instead of reading it: one physical line per key, the escape present, both ARBs parse (`python -c "import json;json.load(open('lib/l10n/app_ar.arb',encoding='utf-8'))"`), and a `.strings` value single-line with the escape |
| One changed Arabic word arrives as a 25-line diff in `app_localizations*.dart`, and a hand-edited ARB and a stale generated getter can disagree with nothing turning red | Two facts that meet. The committed generated files were produced by an **older Flutter's formatter**, so running `flutter gen-l10n` today re-indents the delegate list and the error block and drops one blank line after an import: measured 2026-10-31 as **11 added / 14 removed** in a 4,861-line file. And **no row reads the generated files**, so the ARB is the only source anything checks — the getter is what renders. | Change the ARB, run `flutter gen-l10n`, and if the rest is formatting churn keep **only** the lines carrying your string. Then prove the hand-patch is what the generator emits: regenerate and confirm the difference is whitespace only (measured the same day: `0 added / 1 removed` on `app_localizations_ar.dart`, that one line being the import's blank). Pin the string as a literal in a test (#486/#491 shape) — that is the row that turns a disagreement red, and it is why the pin is not decoration. |
| A Kotlin test that quotes Arabic **fails to compile** with `error: illegal unicode escape` pointing at a comment | kapt generates Java stubs, and Java rejects `\u` in a **comment** as well as in a bad literal. A KDoc line that says "spell them as `\u` escapes" — or any prose containing a bare backslash-u — kills the build for the whole test source set, with the caret on the prose (2026-10-31, on #514's `BlockWindowCopyTest`) | Never write a bare `\u` outside a string literal: name the codepoint in words (`U+2068`) or write the escape only inside a quoted string, where the compiler expects it. If the stub error names a comment, read the KDoc first — the code below it is usually fine |
| A mutant run leaves you with **less code than you started with** | The restore step was `git checkout -- <file>` on work that was not committed, so the implementation vanished and the script then reported whatever stale XML the previous run had left — three "mutants" that each reddened the same row (2026-10-31, on #515) | Commit before mutating, or restore from a `cp` backup and compare it afterwards: `cp f /tmp/f.bak`, mutate, run, `cp /tmp/f.bak f`, then `diff -q f /tmp/f.bak` must be silent. Clear `app/build/test-results/` before each run as well, so a compile failure cannot be read as a result |

## 7. Definition of done (tests)

A change is done when **all** of these are true (`AGENTS.md` §3): the API unit suite is green, the probe
is green **including the new checks for the behaviour you changed**, e2e is green, the platform suites
for what you touched are green, a test exists that *failed before* the fix, and the docs (changelog,
ADR if the decision was architectural, this guide if the procedure changed) are updated.

**Hardware cleanup is part of done (issues #170, #217).** A run that leaves the device admin standing
is not finished (§7 of `AGENTS.md`). The documented route for **every** build is the app's
**REMOVE PROTECTION (PARENT PIN)**, then `adb uninstall` (§5); that removal is Knox-aware on Samsung
since #186 and is the route the product itself uses. **`dpm remove-active-admin` is a last resort, not
the debug cleanup**: it removes AOSP's admin but on a Samsung whose admin came from the system sheet it
leaves Knox's registry row, and the next UI activation fails with "Admin is already added" until the
component is renamed (#202, #217). It may be used off Samsung, or for an admin set with
`dpm set-active-admin`, and the run log must say so. A **release** build deliberately does not carry `testOnly` — it would make
the APK replaceable without the parent's consent — and is cleaned up exactly the same way, through the
app's PIN gate. Never add `testOnly` to a release manifest to make a cleanup easier:
`PlayMergedManifestTest` / `FullMergedManifestTest` assert its absence in both release merges.

### A PR that touches the probe must not narrow it — and that is now machine-checked

`AGENTS.md` §4 forbids weakening a check to make a gate green, but until now the rule was only
enforceable by a tester reading the diff by eye. That is not a control: PR #65 rewrote the signing
helper and moved two targets to gates inside a **225-added / 43-deleted** change to
`services/api/scripts/qa-probe.mjs`, and an assertion that quietly disappears looks exactly like an
assertion that was renamed.

```bash
node scripts/check-probe-integrity.mjs                                  # origin/main -> working tree
node scripts/check-probe-integrity.mjs --base origin/main --head origin/<branch>
node scripts/check-probe-integrity.mjs --base 68dd367 --head 68dd367 --stats   # call-site counts
node scripts/check-probe-integrity.mjs --selftest                       # the gate's own test (27 cases)
```

It compares the **sets of assertion names per severity** (`check` gating, `target` tracked, `note`
advisory) and fails on an **unacknowledged removal or demotion** (`check` -> `target`/`note`), while
reporting additions and promotions (`target` -> `check`) as information. A legitimate rename is
allowed but must be *written down* in `scripts/probe-gate-acks.json` with a reason — deliberate
friction, so no assertion vanishes without a sentence saying why. Since #660 a rename ack may carry
`renamedTo`, and the checker requires that replacement to exist in the head at the same or higher
severity (`check` ≥ `target` ≥ `note`), failing on a missing or demoted replacement; a reason starting
`Label only` or `Renamed` (also `relabel`/`moved`, case-insensitively) must therefore carry
`renamedTo`. Since #683 the checker also requires `renamedTo` when a removed assertion gains a
same-kind assertion in the head, regardless of reason wording — a retirement reason paired with an
unrelated same-kind addition needs `renamedTo` too, or that addition must land in a separate diff. For
a live ack (one whose name this diff removed), the `renamedTo` must be newly added — absent from base
— and unique across all acks (a global invariant, not per-diff), while historical acks whose names the
diff did not remove keep passing. An older `--head` ref is expected to fail when the current ack file's `renamedTo`
targets were added after that ref, because the ack file is validated against the head, not the base.
Read that file's entries when you review the diff; each one cites who verified it and where.

Two honest limits, so nobody over-trusts it: loop-generated assertion names collapse into one entry
per family, so it detects *a family disappearing*, not *one iteration of it*; and dynamically built
names cannot be compared at all (the script counts those and says so). It narrows a reviewer's search
— it does not replace the reviewer.

The scanner reads the first argument **across line breaks**: `check(` with its title on the next line
is compared like an inline one (fixed in #310). Before that fix the per-line matcher could not cross
the newline, so nine wrapped calls in `qa-probe.mjs` were invisible — on `68dd367` it saw **132 of 141**
`check(`/`target(` call sites, counted each of the nine as neither added nor removed, and a PR that
deleted one passed. `--stats` prints the per-kind call-site count, so this coverage is measured rather
than inferred. `--selftest` (27 cases, also run by `workflow-lint.yml`) pins the inline, wrapped and
interpolated forms, the demotion path, the deleted-call case, and the #660/#683 rename-ack rules
(replacement severity/uniqueness/newly-added, and the same-kind-only trigger); its stated **mutant** is the old
per-line matcher, under which the deleted multi-line call is reported as nothing (CLI exit `0`) and the
self-test fails. On `68dd367` the fixed tool sees **141/141** call sites.

### A screen that claims to be localized can still print an enum value

A `grep` over string literals finds the words a screen writes. It cannot see a **wire value** reaching
`Text()` from an API field — and three of those reached the Arabic family screen in #420. They were
found by the reviewer (Claude, 14:47Z), not by any gate:

| Shape | What an Arabic parent saw |
|---|---|
| `Text(p.role)` | `owner` |
| `'${invite.role} · ${invite.permissions.join(', ')}'` | `guardian · location, alerts` |
| `p[0].toUpperCase() + p.substring(1)` | `Rules`, `Location`, `Alerts`, `Social` |

All three are the defect `alertTitleFor` exists to prevent for alert categories (#159): an **enum from
the server** rendered as if it were copy. The #419 inventory was built from string literals, so it
could not list them.

**Review checkpoint** — on any PR whose claim is "this screen is localized", list every `Text(` whose
argument is neither a literal nor an `l10n.` getter, and say which label function renders each one:

```bash
cd apps/parent-app
grep -rn "Text(" lib/features/<screen>/ | grep -v "l10n\." | grep -v "'"
```

The labels live in one place per value family — `mfaResetRoleName` for member roles,
`familyPermissionName` for invite scopes, `alertTitleFor` for alert categories, `webCategory` for
filter categories — and each returns the **raw wire value** for anything it does not know, on
purpose: an unmapped value is visible in a screenshot instead of silently disappearing.

**The mutant**: delete one branch of the label function, or render the field directly. The Arabic row
that asserts the rendered word (the role and permission rows in `test/family_screen_l10n_test.dart`)
must go red. A row that stays green is asserting a heading, not the value.

### A row can assert the right key and still prove nothing about the screen

#424 shipped 18 keys and one Arabic row. Claude planted **four** faults on that head and all four passed
457/457 — the two snackbars swapped, `Ring device` back to an English literal, the dialog title back to
English, and `Enter a label` back to English. The row asserted the app-bar title, which was the one
string it could not be wrong about. #415 and #414 had the same shape (F1/F2/F6, M6/M8): a row that checks
a heading, an empty state, or "no overflow" is a **layout** claim wearing a translation test's name.

So, on a localized screen, each row says which **value** it pins, and the set of rows covers the
surfaces a parent actually reads:

- the sentences with **placeholders** (`Battery: {pct}%`, `Last update: {time}`, `Geofence "{name}" added`) —
  the placeholder is where a wrong key renders a plausible string;
- the **branches** that pick a different key for a different state (the two queued snackbars by command,
  `unknown` when the ping has no timestamp);
- the **dialog and sheet** copy, not only the scaffold's;
- the **error path** — `readErrorText`'s fallback, and any `Text(_error!)` the form shows.

**The mutant**, and it is the cheap one to run. Plant one fault at a time. Each fault must turn at least
one row red, and the row that goes red must be the one for the surface you broke; one row may catch
several faults. If four faults leave the suite green, the rows are checking the scaffold. The count to
beat is not "how many rows" but "how many faults the rows catch".

### The live gates must run against a non-UTC database (issue #53)

A clock or time-zone bug cannot show up when the author's database, API and test runner all sit in
UTC — PR #52 shipped a queue that expired every command on any other host and its gates were green.
Before claiming `qa-probe` / `e2e` green, set the test database to a non-UTC zone once:

```sql
ALTER DATABASE familyshield SET timezone = 'Asia/Dubai';   -- then reconnect / restart the API
SHOW timezone;                                             -- must print Asia/Dubai
```

Raw SQL rule that follows from it: never compare a column to `NOW()`; bind the instant from
application code (`${new Date()}`) and declare time columns `@db.Timestamptz(3)` in Prisma.

### Workflow trap: `secrets` in `if:`

A step or job `if:` that references `secrets.*` makes GitHub reject the entire workflow file. The only
symptom is a failed run **named after the file path** (`.github/workflows/ci.yml`) with zero jobs, while
`workflow-lint` (a separate file) stays green. `scripts/check-workflows.mjs` now reports it as an error.
Pattern to use instead: put the secret in `env:` and test the variable inside the `run:` body.

**In CI:** the `probe-integrity` job in `.github/workflows/ci.yml` runs this on every pull request
(`--base origin/<base branch> --head HEAD`, acks read from the PR's merge ref) and fails the PR on a
removed or demoted assertion. It runs unconditionally rather than behind a path filter, so a PR that
does not touch the probe shows the job green on a no-op comparison instead of absent.
`workflow-lint.yml` runs `--selftest` on every push and PR, including the deleted-multi-line-call case
that the old matcher missed (#310).

### Staging analyzer task size (#962)

For an approved staging OSRA-model window, set `staging_qa_analyzer.own_model_task_size` to true in the private window configuration. Review the Terraform plan for 2048 CPU units and 8192 MiB on the analyzer task. The sizing flag only takes effect while the analyzer is armed. On rollback, check the replacement task uses 512 CPU units and 1024 MiB. The flag controls capacity only. Check checkpoint delivery and live scoring separately.

## P-04 shared add-child widget contract

Run `flutter test --no-pub test/add_child_p04_screen_test.dart`. `OSRA_UX_P04` defaults to false, preserving the legacy `AddChildDialog`; provider overrides enable the new shared form in tests. Cases pin zero POST for an unticked guardian or invalid age, the 1–17 bounds against a pinned clock, exact non-US request bodies, one atomic POST, no jurisdiction picker, privacy bottom-sheet preservation, no draft on reopen, and wizard/dashboard flag behavior. The P-07 Home Add child action must call the same `openAddChildFlow` when that branch integrates; it must not construct `AddChildDialog` directly.

### Parent Home P-07 + P-07-RTL (#1179)

Run from `apps/parent-app`:

```bash
flutter test --dart-define=OSRA_UX_P07=true test/p07_home_screen_test.dart
flutter test test/p07_home_screen_test.dart
```

For the P-07 toolbar (#1922), run `flutter test test/home_toolbar_layout_test.dart`.
Each locale runs with both Android and iOS Material settings. Resize the same
Home screen to 320 and 360 logical pixels of usable width at 200% text, with
a 250% bold check at 320 and a return to 390 at 100%. The test checks title
and action bounds, label height, tap semantics and both Add child destinations.
Removing the width constraint loses the French title. A fixed height clips
wrapped labels. Removing either Urdu clearance fails its own spacing check.

Also inspect a synthetic Home frame with a Nastaliq font at 250% bold.
Check the last stroke of the Urdu action above the toolbar edge and the
space beside the plus. Paragraph bounds alone can miss painted strokes.
The platform settings in the widget test do not establish device or
screen reader behavior. The filter and bottom tabs are tracked in #1923.

- **Shared G4 / P-20 time-request actions:** Home `Needs you` renders `TimeRequestActions` on Android daily-limit requests (`POST /v1/alerts/:id/time-decision`, including `409` winning caregiver receipts), while child-card quick `+15 min` / `+30 min` buttons keep the 5-second local Undo hold over `POST /v1/controls/children/:id/bonus`.
- **Home accessibility (#1577).** The P-07 widget tests use synthetic child cards and a fake API. Compare the localized button name and feedback through touch and Flutter semantics in each supported locale. On supported cards, check the bedtime hint and verify that Undo restores the action after the local hold starts. These tests do not measure native VoiceOver or TalkBack behavior.
- **G5 daily time-left window:** `deviceCommandHistoryProvider` reads `limit=100` (matching the server `listDeviceCommands` cap). If more than 100 commands are sent to one device in a single day so an earlier same-day `acked` grant ages out of that slice, `computeHomeTimeSummary` conservatively drops the aged-out grant and clamps `remainingMinutes` at `0` rather than reading stale `ruleSet.bonusMinutesToday`.
- **Home recorded time vs limit (#1929).** Run `flutter test test/home_recorded_time_1929_test.dart` from `apps/parent-app`. Its 24 cases cover recorded/limit wording with no "left"/"Over by", over-limit neutral bar, invalid/impossible/stale dates and missing amounts as unavailable, dated zero vs unavailable, unlimited vs unconfigured, failed and loaded-empty extra-time history, failed refresh with cached data and recovery, rules loading/failure, iPhone-only zero vs positive, Android zero, EN/AR 320 px / 200% stacking, and one ordered semantics label with no percentage node. On both signed Parent builds with TalkBack on Android and VoiceOver on iPhone, in English, Arabic and French, open Home for a child with a finite daily limit and recorded time: check the recorded amount, limit and caveat are each read once, the progress bar is skipped (no percentage), a zero shows as recorded zero, and unavailable states read their message plus limit without a zero; the next signed Parent pair carries the device row (AGENTS.md §6.6, R2).
- **One number on Home, Screen time and Insights (#1960, #1977).** Run `flutter test test/one_number_everywhere_1960_test.dart test/screen_time_screen_test.dart` from `apps/parent-app`. The first file gives the same family to the three pages, in English and Arabic, with a 2 h limit, 30 extra minutes, the limit lifted for the rest of today, and a permanent No limit; then it checks that the Screen time page shows no "left today" when the amount, the rules or the extra time is unknown. For pictures, run `test/screen_time_frames_1677_test.dart` and `test/insights_v2_frames_test.dart` with `OSRA_FRAME_DIR` set. The Insights answer is written by the test, so the server's own calculation is not covered here. Phone row on the next signed Parent build: read the recorded time and the limit on the three pages one after the other, add 30 minutes, read them again, choose Rest of today, and read them a third time. Extra time sent just before midnight and received after it can still count on different days (#1184).
- **A phone that doesn't send its screen time (#442).** Run `flutter test test/app_info_off_numbers_442_test.dart` from `apps/parent-app`. It covers one phone that is off, the same phone beside an iPhone, two phones with one off, minutes that arrived before it was off, and a phone that sends or never said. Home, Screen time and Insights must show no "0 min" and no "left today" when nothing arrives. Set `OSRA_FRAME_DIR` for the pictures. Phone row on the next signed pair: on a new Full install, leave the "Agree" step in OSRA Kids open and read the three pages; then finish the setup, use an app for a few minutes, and read them again.
- **What an iPhone's web filter can block (#2288).** Run `flutter test test/iphone_web_filter_2288_test.dart` from `apps/parent-app`. It covers an iPhone that reports Apple's adult filter, an older OSRA Kids that doesn't (today's banner stays), an iPhone beside an Android phone, categories an iPhone can't block (never green, never "Blocked"), and lists longer than the iPhone takes. Pictures: `OSRA_SCREENS_ONLY='^child-web-filter' tool/screen_pictures.sh`. The phone's own rows are AF1 to AF6 in `apps/child-ios/QA-IOS.md`.
- **A10 live-arrival pairing claims:** while Home watches an unexpired pairing code in `status: waiting`, `activePairingClaimProvider` re-polls every 2 seconds until a claim arrives, `404` is returned, the code expires, or Home unmounts.
## Android search capture in Full and Play (ADR-0039 R6)

[ADR-0065](adr/0065-android-search-in-both-editions.md#r6-evidence) defines the signed-device evidence for Full and Play. Record capture, upload, Search safety and the configured Parent alert for synthetic searches, then check that paused consent stops collection. Named searches should still follow their own controls when the separate in-app switch is off. Track the signed Play artifact and live form readback in [#939](https://github.com/handfulofluck-lab/osra/issues/939).

## Android Child Full updater (#1425)

Run the two Android JVM suites. The Full updater tests check detached Ed25519 signatures over the
original manifest bytes, package name, strictly newer version, expiry, archive size and hash,
archive signer, and separate trust rules for staging and production. The merged-manifest suite
checks the Full-only installation permissions and private result receiver. Play does not run
the updater.

The Full staging release selects `OSRA_FULL_UPDATE_CHANNEL=staging` and requires
`OSRA_API_BASE=https://api.staging.osratech.com`. The production updater requires
`OSRA_FULL_UPDATE_CHANNEL=production` and `OSRA_API_BASE=https://api.osratech.com`. Its two pinned public
keys verify the same-origin `osratech.com` feed. The staging manifest uses a separate key ID and
public key. Staging allows one redirect from the exact rolling release asset endpoint to the
allowlisted GitHub asset host. Production rejects redirects. With the channel unset, the Full
release has no update feed.

Run `bash apps/child-android/check-full-update-build.sh` to test the Gradle configuration. It
checks that Gradle refuses crossed, missing and misleading API origins and that the generated
Full release, Full debug and Play release configurations contain only their intended updater
fields. This check uses fixture public keys and generates no APKs.

For the combined preflight, record the two stable-key Full staging builds and their version codes.
Install the first non-debuggable, non-`testOnly` APK, pair on staging, and check the update with the
approved second signed manifest. Record whether Android shows its confirmation, that the version
increases, and that pairing, protection and command delivery survive the restart. With install
permission off, verify that the child is asked to open system Settings and the Parent Phone setup
screen reports the missing grant. The local tests do not cover device timing or the rolling release.

### Retained update recovery and blocked notifications (#1809)

Begin on a signed, paired Full staging build that contains the retry code and select a strictly newer signed target. Keep Android package verification and OEM security enabled. Record the installed version, target and channel at the first callback, plus the post-upgrade build and pairing result. An ADB install establishes a new baseline only.

- Exercise boot, unlock with the accessibility service active, foreground, and a normal periodic check. For the same currently signed manifest, the next eligible attempt re-verifies and reuses the private retained APK. Expect one outstanding installer session per package and a 15-minute same-target retry floor. A changed target or a restored install permission does not inherit that floor. On Android 12 or newer, confirm an inactive, uncommitted OSRA session older than five minutes can be discarded while an active or committed session survives. Wait through an eligible retry and ensure the worker makes no second APK transfer. With no reachable signed manifest, the automatic retry waits for the feed.
- Run with app notifications enabled, disabled at the app level, and blocked only for the `full_update` channel. On the paired Child Home, verify the installer action is available without the notification when Android requests confirmation. Parent distinguishes unavailable notices, definite verifier rejection and a generic refusal. After an explicit rejection, verify the explanation remains visible and Continue re-verifies the retained APK before opening Android’s ordinary installer. Android still decides whether installation can continue. Install notices reuse the six-hour same-target throttle. The Parent feed keeps the first blocked reason once per enrollment and target version.
- Keep the automatic-install, system-confirmed install, and OS-refusal results separate. On each device check that the same pairing survives and the device reports the newer installed version before accepting OTA. Record the installer/initiator and exact callback on the private test trace. Run the same rows on Samsung and MIUI without assuming the refusals have the same cause.

### One-phone staging update test (#1534)

A push to protected `main` publishes the signed Full APK to `staging-child-test`. Stable remains
on `staging-child-latest` until a reviewed promotion. Both channels use the same staging signing
identity. Test and stable manifests name different exact APK URLs.

Include the Full updater R8 fix (#1538) in the first combined build with this channel.

1. Use the leased staging Full handset and a staging parent session with device permissions.
   The API must be deployed with the existing explicit staging scope and the channel migration.
2. Install a channel-aware, signed Full staging build on the pilot through the approved device
   procedure if it is still on an earlier build. The earlier updater only knows the stable feed.
   Preserve the current OTA proof window and pairing before starting this separate pilot.
3. Set `{"channel":"test"}` on the pilot via `PUT /v1/staging/devices/:id/update-channel`.
   Its existing own-device command poll returns the test selection after validating the device HMAC.
   A missing or failed poll selects stable. Allow the poll to run and record the installed version.
   A flaky connection can switch to stable and queue another check when the test poll succeeds again.
   The shared anti-rollback checkpoint keeps the installed version from moving backwards.
4. Verify on the pilot that the next combined test build installs and preserves pairing, protection,
   data and command delivery. Record its exact versionCode and complete the regular release checks.
5. In the **Child Android** workflow, run **Promote staging update** on `main` with that versionCode.
   Promotion verifies the detached test manifest, hashes and checks the exact downloaded APK and
   verifies its signer before it publishes the same bytes with a freshly signed stable manifest.
   Leave `version_code` blank when manually dispatching the regular Android test suite.
6. Send `{"channel":"stable"}` to remove the pilot from test. If stable is behind the installed
   pilot build, the device waits for a newer stable release. The checkpoint is shared across channels.

Run `node --test scripts/check-staging-update-manifest.mjs` for synthetic promotion receipts and
failure cases. For the updater crash regression, inspect the minified Full candidate's Moshi adapter
target, then record a signed-manifest parse and worker result on the approved pilot.

### The self-update test while publishing is on hold (#1425)

`.github/child-android-publish-hold` stops every publication of the child app. One test may pass it: two commits
named in `.github/child-android-update-test.json`, each published once and in order to the **test** channel, until
Sat 2 Jan 2027, 18:00 UAE. The stable channel, the promotion and Google Play stay on hold.

1. Name the two commits in the file, in a pull request that Ahmed has read. Both are on `main`, the second contains
   the first, and `child-android` passed on both. The first must contain #1791.
2. Right before each run, read on staging which phones have `updateChannel = "test"`. Before the first run no phone
   may be there. Before the second, only the Redmi. If the list can't be read, stop.
3. In **Child Android**, run the workflow on `main` with `update_test_commit` (the full commit) and
   `test_channel_phones` = the number just read: `0` for the first commit, `1` for the second. Any other number
   publishes nothing. Leave `version_code` blank. The build number is that run's number.
4. After the first run, download `child-update-test-<commit>.apk` from the `staging-child-test` release and compare
   it with the `.sha256` file beside it. Install this file by hand. The Full app is a separate app from the Play
   one (`com.osratech.child.full`), so it is paired anew. Then a parent of that family puts it on `test`.
5. The second run's file reaches the phone only over the air.

6. Before the second run, compare by hand the kept first APK, its `.sha256` file and the hash in the first run's log.

A run that fails before "Keep this exact file and its hash" can be started again as a new run. After that step the
commit counts as used. **If that step fails, or a run says that a kept file is missing, unfinished or unclear, both
commits are stopped.** Then do nothing: start no run, delete no file, upload no file, and write on osra#2481. `node --test scripts/check-child-update-test.mjs` runs every refusal and the job's own
condition. After the test, remove the file, its script and the gate job.

### Self-update status in the capability report (#1684)

The Full capability report carries an `update` block beside `pendingUpdate`: the actual `production`,
`stable` or `test` channel, the terminal `lastCheckAt`, one of `up_to_date`, `downloaded`, `prompted`,
`installed` or `failed`, and an enum-only `failureCode` when failed. Play omits the block; there is no
Android `source` field. `downloaded` means verified, retained and installer-session committed, not
installed. Only the Full package-replacement receiver reports `installed`, after the existing tamper
alert and with the new build in `client.build`. A verified APK that cannot be retained stops before
installer commit and reports `failed/storage`, never a false `downloaded`.

The terminal check tuple is committed atomically and read from one preference snapshot under the same
lock. A process death before commit leaves the previous result; a death after commit but before upload
leaves the accepted fingerprint unchanged so a later worker retries. A failed worker-state commit retries
with WorkManager backoff and never triggers an upload. A worker's `downloaded` write is skipped when an
installer callback has already recorded a newer outcome. Installer broadcasts persist first, show their
existing prompt/alert, then upload through `goAsync()` on IO, never by blocking the broadcast main thread.
A missing manifest is `failed/bad_manifest`; only a verified `NOT_NEWER` is `up_to_date`.

Changed channel/result/failure code triggers an immediate report; a `lastCheckAt`-only change waits for
periodic telemetry. Run `testFullDebugUnitTest` for atomic recovery, commit failure, callback ordering,
exact failure codes and the non-blocking broadcast row, and both `testFullDebugUnitTest` and
`testPlayDebugUnitTest` for the report shapes and Retrofit enumeration that asserts every `ApiService`
method sends the client header. Device proof remains the ADR-0060 over-the-air row on the Redmi and
Flip4, not a claim from these JVM tests.

### Update alerts that name the build (#1799)

A refused update (`update_blocked` with `targetBuild`) names the waiting build and the child phone's own
button, `full_update_guide_continue`; if that button's text changes, change the seven
`alertBodyUpdateBlockedVersioned` and `alertBodyUpdateNotificationsBlockedVersioned` lines too. The
`replaced` alert carries `metadata.build`. A missing or unusable number keeps the older wording. Run
`flutter test test/update_blocked_1704_test.dart test/update_blocked_frames_1704_test.dart` in the parent
app and `vitest run test/update-blocked-1704.test.ts` in the API; the API file also covers closing
`update_blocked` and `update_overdue` alerts once the phone reports the build.

## Free access for test families (#2484)

`PAIRING_NEEDS_PLAN=true` asks a family for a plan before its first device. Families that test today, and the accounts of
the stores' reviewers, get a grant first, with a one-off ECS task from the API image (AWS IAM decides who may):

1. `["node","dist/ops/plan-grant-cli.js","--connected","--until","2027-03-31"]` counts the families that have a connected
   device and no plan. It changes nothing.
2. The same with `"--apply","<families>"` and the number from step 1 gives them the plan to the end of that day, UTC. With
   another number it changes nothing.
3. One family: `["node","dist/ops/plan-grant-cli.js","--family","<familyId>","--until","2027-03-31"]`. Again with another
   day moves the end.

A grant ends on its day without a warning, so write the day down.

## Which build is a device on (ADR-0060, #1683)

The server keeps each device's current build, the previous one, when it changed, and the last 50 builds
(`DeviceClientBuild`). Nobody asks it over HTTP: the ops tool runs as a **one-off ECS task from the API image with
the API's own task role**, so who may run it is AWS IAM (Claude and Codex only, the team's AWS rule).

1. Run task: the environment's API task definition, the API service's subnets and security group, container
   command override `["node","dist/ops/client-versions-cli.js","--device","<deviceId>"]` (or `--child <id>`,
   `--family <id>`, `--census`).
2. Read the one JSON line in the task's log stream (`api/api/<taskId>`): `client_version_lookup` lists per device
   `app, version, build, flavour, osVersion, lastSeen, changedAt, previousVersion, previousBuild`, the Full
   updater's last check (`update`) and the last 10 history rows; `client_version_census` gives counts per
   app/edition/version/build split by last seen (24 h, 1-7 d, 7-30 d, older), plus pending and never-reported.
3. Read `lastSeen` beside the build: an offline device shows its last known build, not a current one.

Output is ids, build facts and counts only (no names, emails, labels, hardware model, location or content), read
in a READ ONLY transaction. Each API environment also logs one `client_version_census` line a day (hourly tick,
one Redis claim per UTC day), so Logs Insights can chart builds over time:
`fields @timestamp, devices.total, devices.neverReported | filter msg = "client_version_census"`.
A build change logs `client_build_changed` (info) with `deviceId, app, flavour, fromBuild, toBuild`.

Tests: `services/api/test/device-build-history-1683-db.test.ts` (real Postgres, needs `OSRA_TEST_DATABASE_URL`),
`device-build-1683.test.ts`, `client-versions-ops-1683.test.ts`.

## Child-wide internet receipt status contract (#969)

Run `pnpm --filter @familyshield/api exec vitest run test/child-internet-status-969.test.ts`. It checks
the shared read-time mapping (`pending`/`delivered` at or after `expiresAt` → `expired`/`unconfirmed`) in
both `latestChildInternet` and `listDeviceCommands`, read-time `supersededBy` for strictly later
`pause_internet`/`resume_internet` commands on the same paired target (equal timestamps never supersede,
removed/unpaired or unmatched devices stay `unknown`), the single extra read limited to the child's
paired target devices, the exact expiry boundary and the single timestamp taken after the last awaited
read, plus the older per-device command negative control. Related suites used locally alongside it:
`controls.test.ts`, `commands.test.ts`, `devices.test.ts`, `command-status-item27.test.ts`.

Local evidence note: on the Windows development host the focused suites passed; a full API suite
attempt ended in a process exit 139 (segfault) with no assertion failure shown, so the full-suite
evidence is the hosted CI `api` job on the PR.

### Conditional group retry write follow-up (#969)

Run `pnpm --filter @familyshield/api exec vitest run test/child-internet-retry-969.test.ts` for the
route/unit rows (400 malformed `retryOf`, 409 `retry_stale` across all four pause/resume aliases, the
eligibility matrix, `retryChecked` response, flag-gated `conditionalRetry: 1`, reject-all switch and
group/per-device timestamps). With a dedicated loopback `OSRA_TEST_DATABASE_URL` and
`OSRA_REQUIRE_DATABASE_TESTS=1`, run `test/child-internet-retry-969-db.test.ts` for the synthetic
PostgreSQL rows: strictly increasing group/per-device timestamps with a backwards clock, a retry
serialized behind the child row lock while the roster changes (stale, no rows), a per-device enqueue
that refuses after unpair while waiting, and reject-all writing nothing. The database suite creates
and drops its own schema. Rollout: turn `INTERNET_CONDITIONAL_RETRY_ADVERTISE=1` on only after every
API task runs the enforcing build; `INTERNET_CONDITIONAL_RETRY_REJECT_ALL=1` is the emergency 409
switch to turn on before turning advertisement off. Both flags are classified in
`scripts/check-production-taskdef.mjs` (`"0"`/`"1"`, absent = off).

## Parent Reports fallback and pending family metadata (#1932)

Run `flutter test test/reports_fallback_1932_test.dart` from `apps/parent-app`. It covers: initial
legacy 7/30 fallback; switching from a successful 7-day Insights visit to a 14/30-day 404 fallback
keeping the 7/14/30 selector with the requested window selected; a 500 not becoming a fallback and
Retry refetching the same range; pending `familyProvider` metadata withholding the usage claim in
both Insights and legacy Summary (empty report and one-URL-visit cases for iPhone-only, Android-only
and mixed devices); inline family-error retry; compact accessible window names (`reportWindowDays`)
and 320 px / 200 % EN/FR/AR layout cases. Existing related suites: `insights_v2_test.dart`,
`iphone_empty_states_test.dart`, `error_text_test.dart`, `reports_narrow_text_test.dart`.

## Parent P-05 install share sheet (#1431)

Local Dart checks (no device, network or outbound share):

1. `cd apps/parent-app && flutter test test/pair_p05_share_1431_test.dart` — 15 cases covering the approved localized line + `\n` + `kInstallShareUrl` direct share, URL-only clipboard fallback on unavailable/failed, cancellation/ambiguous leaving clipboard and snackbar untouched, duplicate tap while pending, failed clipboard write, covered/deleted route, fast repeat tap after return, all seven locales, no family/pairing/device/server data in share or copy output, and platform-channel outcome/origin mapping.
2. Confirm the seven `pairP05InstallShareText` values in `lib/l10n/app_*.arb` remain byte-identical to the settled copy (`7773078329`, `7773088317`, `7773142742`) and the fallback copy remains URL-only. Do not replace the fallback with the guidance line.

Native source controls (isolated fixture against `MainActivity.kt` / `AppDelegate.swift`; no handset claim):

- **No-callback retry:** launch a share and deliver no `onResume` or `onWindowFocusChanged`. At 60 s the Dart call settles `ambiguous` and the P-05 button re-enables; taps before 120 s return `ambiguous` without opening another chooser; at 120 s (and at 130 s in the fixture) the next tap opens a new chooser.
- **Stale timer control:** start share A, finish it by return or let its 120 s bound clear `chooserLaunched`, then start share B and replay A's old 60 s and 120 s callbacks. B's pending result and chooser-in-hand state must survive; removing the launch-id guard must fail this control.
- Also check focus loss/regain without pause, pause then resume, `ActivityNotFoundException` → `unavailable`, other launch errors → `failed`, destroy → `ambiguous`, and exactly one result per call. On iOS check the free/busy/dismissing/inactive-scene `sharePresentationBlocked` controls, Swift parse, and completion mapping; `copyToPasteboard` completes as `presented` without Dart copying again.
- Still separate build/device rows: physical Android chooser and focus behavior on Android 7.0+ (minSdk 24), iOS/iPadOS 15.0+ cancellation/error behavior and real iPad popover placement, packaged builds and the live `https://osratech.com/install`.

## Message previews without their own switch, server (#1981, ADR-0090)

From `services/api`:

1. `npx vitest run test/preview-permission-1981.test.ts test/market-gate.test.ts`: each condition alone turns the
   permission off; the permission never returns to an earlier value in any history of up to four changes; the word the
   parent gets; what a parent's answer must not contain.
2. With `OSRA_TEST_DATABASE_URL` set: `npx vitest run --pool=forks test/incoming-previews-1981-db.test.ts
   test/message-replay-1981-db.test.ts`: the new columns, a new pairing, reports that arrive at once, real saves.
3. `node scripts/check-production-taskdef.mjs --selftest` from the root: production refuses `INCOMING_PREVIEWS_ENABLED`.

To try it on a test server, set `INCOMING_PREVIEWS_ENABLED=true` and use a family with a known time zone outside the
United States. A family in the United States gets no notice and no permission there either. Owed on a real phone, once
the phone part exists: switch an app off while a preview waits on the phone, and nothing arrives.

## An update of OSRA Kids on Windows that isn't confirmed (#624)

What the computer and the server agree on:

- Before the installer starts, the computer makes a new `updateId` (a UUID, a new one for every try), keeps it on disk and sends
  `POST /v1/devices/:id/update-start` with `updateId` and `build`. **It begins only after a 204.** It may repeat the same
  id. The time counts from the first try since the last confirmation. When it doesn't begin after all, it confirms that id too.
- The version that runs afterwards, new or old, sends `POST /v1/devices/:id/update-confirmed` with that `updateId` once its service
  runs and its web filter answers, or once it knows that this family has no web filter. It repeats that until it gets a 204.
- After ten minutes without a confirmation the parents get one alert (`update_not_confirmed`), and a later confirmation closes it.

From `services/api`:

1. `npx vitest run test/computer-update-624.test.ts`: only the computer itself may send either, with exactly the agreed body.
2. With `OSRA_TEST_DATABASE_URL` set: `npx vitest run --pool=forks test/computer-update-624-db.test.ts`: the ten minutes, late, repeated
   and crossed answers, several servers at once, a protection that has ended, a database from a backup.

From `apps/parent-app`: `flutter test test/own_alert_titles_2167_test.dart`: title and sentence in all seven languages, and the title
without a name. Owed: a real update that is cut off, on a Windows computer with a test family.

## The server asks an app's switch for every message

From `services/api`, with `OSRA_TEST_DATABASE_URL` set: `npx vitest run --pool=forks
test/app-switch-every-message-db.test.ts`. The app off before the message, off while it is being checked, off and on
again, no stored choice, a damaged map or value, both names of X, and a batch with one app on and one off.

On a real phone: open a chat of a watched app, take the phone offline, switch the app off in the Parent app, write a
test message, and go online again. No alert comes.

### Website illustrations for Maya’s day (#2659)

Run `python3 scripts/site/art/check_recipes.py` from the repository root.
All 100 combinations of scene, supported layout, language and draft or final
settings must pass. This uses stand-ins for the Blender drawing functions.
Follow the [artwork instructions](../scripts/site/art/README.md) for the
separate visual review of the renders with the English and Arabic pages.
