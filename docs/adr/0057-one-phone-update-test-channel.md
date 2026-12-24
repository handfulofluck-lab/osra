# ADR-0057: One-phone test channel for the Android Child Full self-update

- **Status:** proposed
- **Date:** 2026-12-05
- **Deciders:** Claude (architecture); Karim chose the reviewed-on-`main` route over a temporary
  branch exception to the `ci-test` environment (5 Dec 2026, 15:12 UAE: "I agree, go ahead")
- **Builds on:** #1425 (Full self-updater), #1441 (stable update key), #1418 (CI-test signing,
  `publish-staging` job). Production updates (`FULL_UPDATE_CHANNEL=production`, keys `m1`/`m2`,
  offline manifest signing #593) are **not changed** by this ADR.

## Context

Every staging Full child build bakes in one manifest URL,
`…/releases/download/staging-child-latest/latest.json` (`FullUpdateConfig.forBuild()`,
`FullUpdateEndpoints.staging`). The `publish-staging` job in `.github/workflows/child-android.yml`
publishes a new signed manifest on **every push to `main`**. So every staging phone (the Flip4, Ahmed's
phones, the test families' phones) takes every update at once. Nobody can try an update on one phone
before the rest get it. That is tolerable for this week, and dangerous for the beta: a broken
self-update would remove protection on every phone at the same moment.

Two constraints shape the answer:

1. The CI-test signing identity and the staging manifest key (`s1`) live in the `ci-test` environment,
   which only `main` can use. Karim chose not to open it to a branch, even for an hour.
2. A child must never be able to move their own phone to another channel, and the update checks
   (Ed25519 manifest signature, exact APK URL, package, signer, SHA-256, size, versionCode never going
   down, 30-day expiry, checkpoint against rollback) must stay exactly as they are.

## Decision

**A canary channel, then a manual promotion.** Only code that is already on `main` is ever signed.

1. **Two staging channels, both baked into every staging Full build.** `stable`
   (`staging-child-latest`, today's release) and `test` (a new rolling release, `staging-child-test`).
   Each has its own exact APK URL (`osra-child-full-staging.apk` /
   `osra-child-full-staging-test.apk`) and its own manifest. Both use the same key `s1` and the same
   `FullUpdatePolicy`. Production builds have no test channel at all: the `production` branch of
   `FullUpdateConfig.forBuild()` is not touched.

2. **A push to `main` publishes to `test` only.** The `publish-staging` job's target changes from
   `staging-child-latest` to `staging-child-test`. Nothing else in that job changes (same main-only
   `if`, same `ci-test` environment, same signer check, same digest and detached-signature checks
   before any release call).

3. **Promotion is a manual `workflow_dispatch` on `main`** (new job `promote-staging`, same
   `ci-test` environment, `contents: write` on that job only). It takes the **exact APK bytes**
   already on `staging-child-test`, checks their SHA-256 against the signed test manifest and their
   signer against `OSRA_CI_TEST_CERT_SHA256`, writes a new manifest for the `stable` URL with
   `scripts/staging-update-manifest.mjs`, verifies its detached signature against
   `OSRA_FULL_UPDATE_STAGING_KEY`, and only then uploads to `staging-child-latest`. It never rebuilds,
   so what the canary phone ran is exactly what everyone gets. The dispatch input names the expected
   versionCode, and the job refuses if the test release holds a different one (no promoting a build
   nobody tried).

4. **Who follows `test` is a server-side, per-device setting, set only by the parent.**
   - New nullable column `Device.updateChannel` (`null` = stable; `"test"` = canary). Staging only:
     the route that writes it is registered under `routes/staging.ts` and answers a plain 404 unless
     the staging switch holds, exactly like the #1319 fixtures.
   - `PUT /v1/staging/devices/:id/update-channel` with body `{ "channel": "stable" | "test" }`,
     `requireParent`, the device must belong to the signed-in parent's family (403 otherwise), the
     write is audit-logged. No parent-app screen in this ADR: the team calls it with the test
     parent's session. A screen, if wanted, is a separate UI/UX Bureau item.
   - The child reads the value from a response it already fetches with its per-device HMAC
     credentials (the command poll or rules sync; the implementer picks the existing one and names
     it). The child maps it through a fixed allow-list: `"test"` selects the baked test endpoints;
     anything else, a missing field, an old server or a failed request selects `stable`.
   - **Nothing on the phone can choose the channel**: no intent, exported component, setting,
     deep link, debug flag or local file. The child caches the last server value only to survive a
     restart, in the same encrypted store as its credentials.

5. **Rollback protection keeps working across channels.** The update checkpoint stays one value per
   phone, not per channel. A phone that took test build N+1 and is moved back to `stable` refuses the
   older `stable` manifest (`NOT_NEWER` / `STALE_MANIFEST`) and simply waits for the next promotion.
   It never downgrades.

## How the team uses it

1. A combined build merges to `main`; CI publishes it to `test` only.
2. One chosen phone (normally the Flip4) is set to `test` with the PUT above. It updates itself.
3. The team runs the update rows on that phone (pairing kept, protection kept, data kept,
   versionCode N to N+1).
4. If it is good, someone runs **Promote staging update** on `main` with that versionCode. Every
   other staging phone updates. If it is bad, nothing is promoted; the fix merges to `main` and goes
   to `test` again.

## Alternatives rejected

- **Open `ci-test` to one branch for about an hour.** Faster, but it lets non-`main` code be signed
  with the key every staging phone trusts, and needs an environment settings change each time.
  Karim chose the reviewed route.
- **A channel switch in the child app behind the parent PIN.** The PIN screen runs on the child's
  phone, and a child who learns the PIN could move the phone. It also needs a new screen. A
  server-side setting written only by an authenticated parent is simpler and harder to abuse.
- **A per-phone URL typed in at install time, or a second staging app id.** Install-time choice is
  invisible after install and cannot be undone remotely; a second app id would mean re-pairing and
  would not test the real update path.
- **A second signing key for the test channel.** More secrets for no gain: both channels carry
  `main`-only builds, and the URL allow-list already keeps one channel's manifest from pointing at
  the other's APK.

## Consequences

- **Good:** a bad update reaches one phone, not all. What is promoted is byte-for-byte what was
  tested. No new secret, no environment or branch-rule change, no change to production updates.
- **Cost:** staging phones on `stable` no longer update on every merge; someone has to press
  Promote. That is the point, but it is one more step in the combined-build checklist.
- **Cost:** R3 work (Prisma migration, signing workflow, updater). It rides the next combined build,
  not a one-off release (Karim, 3 Dec).
- **Cost:** a phone on `test` stays on its newest build even after being moved back, until a newer
  promotion. That is the price of never downgrading.

## Falsifiable claims for the verifier

1. A non-`main` run of `child-android.yml` reaches neither `publish-staging` nor `promote-staging`
   (both jobs skipped; no `ci-test` secret read).
2. A push to `main` uploads only to `staging-child-test`; `staging-child-latest` is unchanged.
3. `promote-staging` refuses (before any release call) when the dispatch versionCode differs from the
   test manifest, when the APK SHA-256 differs from the signed test manifest, when the signer
   fingerprint differs, or when the new manifest's signature does not verify.
4. A `stable` manifest whose `url` names the test APK, or the reverse, is refused `BAD_URL`.
5. With no server value, an unknown value, or a failed fetch, the child uses `stable`.
6. A parent of another family gets 403 on the PUT; production answers 404; no route, intent or file on
   the phone changes the channel.
7. A phone on build N+1 from `test`, moved to `stable` holding N, does not install N.
8. A production-channel build contains no test-channel URL (check the built `BuildConfig`).
