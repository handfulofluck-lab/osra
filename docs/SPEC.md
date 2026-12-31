# FamilyShield — Master Specification (reference for implementation agents)

> **Branding convention (2026-09-18):** the product is branded **OSRA (أسرة)**. User-facing
> strings say OSRA; technical identifiers intentionally keep the `familyshield` namespace
> (Dart package `familyshield_parent`, Kotlin `com.familyshield.agent`, C# `FamilyShield.Agent`,
> SwiftPM `FamilyShieldAgent`, the `X-FamilyShield-Signature` header, DB name `familyshield`).
> The support domain left that namespace in #608 and is now `osratech.com` (demo email
> `demo@osratech.com`). Do not "fix" identifier names in code — new code must follow
> this split (OSRA in UI strings, familyshield in identifiers) and document it here.

This file is the ground-truth spec for the FamilyShield monorepo. Implement exactly what is
described here. Rules of engagement:

- Fill `// TODO: KIMI CODE` markers; generate files marked **GENERATE THIS**.
- Do not rewrite existing (DONE) files unless they are broken.
- Do not add new dependencies without updating the relevant manifest.
- Every public function gets a one-line docstring.
- If the spec is ambiguous, choose the simplest interpretation and leave a `// NOTE:` comment.
- Tests: each GENERATE THIS file must ship with at least one passing test.

## Repository layout

```
familyshield/
├── apps/
│   ├── parent-app/          # Flutter parent dashboard (mobile + web)
│   ├── child-android/       # Native Android agent (Kotlin)
│   ├── child-ios/           # Native iOS agent (Swift + Screen Time API)
│   └── agent-desktop/       # Windows/macOS agent (C# .NET 10)
├── services/
│   ├── api/                 # Node.js + TypeScript backend (Fastify)
│   ├── ai-engine/           # Python FastAPI NLP microservice
│   └── realtime/            # WebSocket gateway (Node.js + ws)
├── packages/
│   ├── shared-types/        # TypeScript types shared across services
│   ├── consent-sdk/         # COPPA/GDPR-K consent flow library
│   └── crypto/              # E2E encryption helpers
├── infra/
│   └── terraform/
└── docs/
```

Tooling: pnpm workspaces + Turborepo (JS), Gradle (Android), SwiftPM (iOS), MSBuild (Desktop).
NOTE: `services/realtime/` and `infra/` are reserved for future passes; the realtime gateway
currently lives inside services/api (see §3.12). Superseded for `infra/` by ADR-0028 (2026-11-07 tidy-up):
hosting is AWS Fargate built from `infra/terraform`, so the empty `infra/docker` and `infra/k8s`
placeholders were removed; each service's Dockerfile lives in its own folder.

## Wiring contracts (§12.3)

- API paths must match the route TODOs below exactly.
- WebSocket events use shape `{ type, payload, ts }` published to `family:${familyId}:events`. The
  event types are `alert`, `location`, `live_activity` and `consent_revoked` (a client ignores an
  unknown type). A `location` event carries `{ childId, ts }` and **no
  coordinates**: it only tells an open screen that a ping was stored, and the screen refetches the
  position through the authorised `GET /v1/location/:childId/latest`, so coordinates stay only in
  `LocationPing` (#242). `consent_revoked` carries `{ childId, revokedBy, revokedAt, devicesNotified }`
  and refreshes the family overview, that child's location and an open consent screen — a revocation
  is precisely when that screen must stop saying "consented" (#253).
  The gateway sends `{ type: "ready", familyId, ts }` as the first frame on every socket, after it has
  registered the socket for the family; no event frame precedes it (TR-05). Clients wait for it
  before treating the stream as live (e.g. to end a reconnect spinner).
- Agent internal calls are signed v2 (ADR-0014): `X-FamilyShield-Timestamp` (unix s),
  `X-FamilyShield-Nonce` (16–128 chars, unique) and `X-FamilyShield-Signature` =
  HMAC-SHA256(secret, `"<ts>.<nonce>.<body>"`), where `secret` is the device's per-device secret
  (minted at pair/claim). The server rejects |skew| > 300 s and any reused nonce. The global
  `INTERNAL_HMAC_SECRET` is a service credential only: v2 + `X-FamilyShield-Caller: ai-engine`.
  Body-only (v1) device signatures are refused unless `INTERNAL_SIGNING_ALLOW_V1=1` (rollout opt-in).
- Parent JWTs: `role: "parent"` always; `familyRole` (owner | co-parent | guardian) and `jti` on
  every token. Mutating routes check the Parent row's `permissions` (rules, alerts, devices,
  location); owners hold all; child create/erase, consent and invites are owner-only.

## Data isolation (§12.4 — non-negotiable)

Every route handler that reads a family-scoped resource must go through `requireFamily`
(services/api/src/middleware/requireFamily.ts). Write a test that attempts cross-family
access and expects 403.

## Consent gate (§12.5 — hard gate)

Creating a `Child` record must fail with HTTP 428 unless an active `ConsentRecord` exists
whose jurisdiction matches the family's region.

**Status and withdrawal (ADR-0008).** `GET /v1/family/children/:id/consent` returns
`{ active, reason?, jurisdiction?, consent?, records }`. `consent` is the active record when one
exists; `records` is up to 20 rows ordered by `grantedAt` descending **including revoked and
expired ones**, so a client can show the real method, dates and `revokedAt` after withdrawal
instead of inferring "no record". `POST /v1/family/children/:id/consent/revoke` sets
`revokedAt = now()` on every non-revoked row for the child, queues `consent_revoked` to each of its
devices, publishes the family event and tells every parent of the family (one critical alert with push and one email
each, once per withdrawal; never a reason to delay or undo it); from then on parent configuration writes and device
ingestion/reads answer 428, while safe-direction actions stay available. Withdrawal itself deletes
nothing: existing rows stay until the retention job (`RETENTION_DAYS`, default 90 for raw events;
message texts, calls, text messages and the sender's name in an alert 90 days at most, ADR-0097;
`LOCATION_RETENTION_DAYS`, default 30 for location pings, never above `RETENTION_DAYS` — ADR-0028
decision 5; `ROLLUP_RETENTION_DAYS`, default 365 for usage summaries; `ALERT_RETENTION_DAYS`, default 365
for alerts, which may be lowered but never raised — Play decision 10 B; device commands are kept until
erasure) or until `DELETE /v1/family/children/:id` erases the child. A client must not claim
that withdrawal deletes or anonymises data.

**Account deletion (#442).** `DELETE /v1/family` (owner) deletes the whole family: every child through
the same erasure as `DELETE /v1/family/children/:id`, then the family's rows, every parent and the family.
`DELETE /v1/me` (co-parent or guardian) deletes only the caller's account. Both take
`{ password, mfaCode? }` and answer `401 reauth_failed` on a wrong value; `403 owner_role_required` and
`409 owner_must_delete_family` route each role to its operation. Nothing is kept except `RevokedToken`
ids until their tokens would have expired (at most 8 days), a consent record that a parent gave for a child of an
earlier family (it stays with that child and names the parent only by id) and the database backups until they rotate
out. A deleted parent's tokens answer `401 session_revoked` from then on.
**24 hours after a completed reset (ADR-0031, amendment of 28 December 2026).** The two routes above, `DELETE
/v1/family/children/:id` and `DELETE /v1/devices/:id` answer `409 recent_two_step_reset` with `retryAt` for the parent whose
two-step verification was reset, once the password and the code are right. The web page below shows the time in the
place of the form. Another parent who may do the step doesn't wait.
**After a restore from a backup.** What a family ended stays ended. Triggers (migration 0107) write one `RestoreAct` row
in the same transaction as every deletion, withdrawal, ended access and closed SOS: the kind, a technical id, a few settings
and the time, never a name, address, phone number, birth date or text. With `RESTORE_RECORD_BUCKET` set, the API copies the rows within seconds into
numbered files outside the database that are written once and each carry the hash of the one before; an empty file every
minute shows that the record goes on.
- *Start.* Before the API listens or starts a job it compares both sides. It stays closed when the files hold acts the
  database doesn't know, when a file is missing, when `RESTORE_ID` (a new word for every restore) isn't the one in the
  database, or when the database is a copy at another address. A running API is closed only by acts it doesn't know. While
  the files can't be reached it goes on, the rows wait, and the log says `restore_record_late` after five minutes. A new
  server starts in that time only when the database was in use less than ten minutes ago (`aliveAt`, written every minute)
  by servers with the same settings, and it compares as soon as the files answer. A database remembers the name of its
  bucket and never writes into another one.
- *Replay.* `node dist/scripts/restore-replay.js check --lost-at <time>` counts the acts by kind. After a person compared
  them, `replay` with `--acts <number> --by <who>` does them again in order. It also ends every waiting command, link, code,
  invitation, pairing, running reset and waiting deletion of a family, and marks summaries and digests from before the loss as sent.
  Every running store plan is due at once for the question of §15 (#815), because the backup can't know that the store ended it. It can be repeated
  after an interruption.
- *Age rules.* `check` and `replay` print whether they apply where the command runs. Protection a parent ended stays ended only
  where they do, so it runs with the live server's own task settings. Each child whose protection this record
  ended is looked at after the last act; an older mark says nothing, because a birthday may have opened that child since.
- *What a parent notices.* A changed password or second step can't be brought back: the old one stops working, the parent
  uses "Forgot password", and after a changed second step the 24 hours of #2397 begin. An open SOS goes on being repeated.
  Muted alerts, switched-off mails, a parent's own alert levels and the apps whose messages are checked are as the family
  left them. After an address was taken off the digest list, or a first list was chosen, nobody gets a digest until the
  owner saves a list again, because the record holds no addresses. Protection a parent ended stays ended: a child whose
  new date of birth ended it has none until the owner enters it again. A family's time zone is as they left it, and an older
  consent never shares more or lasts longer than a newer one allowed.
- *What a parent has to look at again.* Everything else is as in the backup: time limits, blocked and allowed sites and apps,
  names, answers to requests. A changed contact list, a muted sender and a changed date of birth are recorded only as "changed",
  and `RestoreRecordState.lookAgain` holds the children concerned (`everybody` when the record had a gap).
- *The one message.* Once the server is open again, `node dist/scripts/restore-message.js check --backup-at <time>` counts
  the parents, and `send` with `--parents <number> --by <who>` emails each of them once, in the language of their app: from
  when until when changes may be missing, and what to look at. The lines about notifications and dates of birth go only to
  the families that `lookAgain` or an emptied digest list names, or to all after a gap. `DigestSend` remembers who got it, so an
  interrupted run is repeated and sends only the missing ones. The Parent app gets the same words
  once per family, as a notice with the key `alertBodyAfterRestoreCheckSettings`; an app without that key shows English.
- *Confirmed addresses.* A parent who confirmed their address after the backup is asked to confirm it once more, and until
  then can't open anything about a child. Alerts still reach their phone.
- *Gap.* The last line names how long before the loss the record was last complete (`completeTo`): a file that couldn't take
  every waiting act doesn't count. Above two minutes `--everybody` is needed: every
  session ends and every parent sets a new password.
- *Answer.* `DELETE /v1/family`, `/v1/me`, `/v1/family/children/:id` and `POST .../consent/revoke` add `confirmed: true` when
  the act is outside, `false` when that is still on its way after three seconds. The act counts at once either way.

Without the setting nothing is copied or compared, and the rows go after 21 days. Every column of every table has its answer
in `services/api/test/restore-inventory.ts`: recorded, safe and why, not covered, or a plain fact. A test fails for a new
column without one.
**Account deletion from a web link (#442 PR 3, Play).** The API serves the page the Play listing names,
`GET /v1/account/delete`: the in-app steps, what is deleted and kept, and a form for the account's email
(English and Arabic, the Arabic right-to-left). The form posts `POST /v1/account/deletion-request {email}`
(JSON or form-encoded; the email is normalised as `/login` does). A well-formed address **always** gets
`202` with the same body (`{ "accepted": true }`, or the same "check your email" page for a form), and the
answer is sent before the address is looked up, so neither the status, the body nor the time says whether
an account exists; a malformed one is `400`. A known address is mailed a link to
`GET /v1/account/delete/confirm?token=`: 32 random bytes, only the SHA-256 stored
(`AccountDeletionToken`), 30 minutes, single use; a new request deletes the parent's older links, and a
request within a minute of the last mail sends nothing. Opening the link spends nothing; the page asks for
the password, and the authenticator code when MFA is on. `POST /v1/account/delete/confirm` checks them with
the same `checkReauth` as the in-app routes (a wrong value shows the form again, `401`, and the link stays
usable), then spends the link with one conditional update
and runs the same erase: the owner deletes the whole family (`DELETE /v1/family`'s `eraseFamilyData`),
anyone else only their own account (`DELETE /v1/me`'s `eraseParentAccount`). An unknown, used, expired or
malformed link gets one "expired" page. Both POSTs carry `AUTH_RATE_LIMIT` (20 a minute, fails closed).
Every page is `Cache-Control: no-store`, `Referrer-Policy: no-referrer` and never framed, and the request
log redacts `?token=` and `?ticket=` values (`lib/logRedaction.ts`).
**The same page without an authenticator (#2379, ADR-0052 amendment).** When two steps are on and no
authenticator is set up, the page asks for the password first and says the same for every such account. The right
password sends a six-digit code to the phone the parent signs in with (`step=code` then deletes); with
`way=recovery` the page takes the password and one unused recovery code instead (`step=recovery`). The code lives
10 minutes, belongs to that one link, and a number verified less than 24 hours ago gets none. After any deletion
on this page the account's address gets one mail with what was deleted and when.
**Deleting the family after seven days (#2400, ADR-0052 amendment).** An owner who has no authenticator, no phone for a
code, no recovery code, no paired child device and no other owner or co-parent gets this offer after the right password
(`step=wait`, with the password again). A changed password, phone or second step in the last seven days gives a page with
the time from which it works. The start needs a first email that was sent. Every parent of the family gets an email and a
push at the start, after three and a half days, a day before and at the end; the stored phone number gets one text message
at the start. `GET /v1/family/deletion` tells every signed-in parent about it, and `POST /v1/family/deletion/cancel {id}`
and the link in the owner's emails (`/v1/account/delete/cancel?token=`, the button on that page) cancel it without a
password. A five-minute job checks the conditions in every round. When one doesn't hold any more, or the password, phone or
a second step changed since the start, it ends the request at once and says so by email and, for seven days, in the app
(`ended` in the same answer; only the owner gets the `reason`). Otherwise it runs the same erase at the end. It never deletes less than 24 hours after the last reminder to the owner; `deleteAt` moves instead. After another parent has cancelled
a request, the next one waits 14 days: only its owner can cancel it (`canCancel`, `403 owner_only`), or support with
`scripts/family-wait-stop.ts`. No route starts, shortens or finishes it for somebody else (`lib/familyDeletionWait.ts`, table `FamilyDeletionRequest`).
**When the owner deletes the family, every parent is told (#2401).** In the app and on the page alike: the owner gets
the mail above, every other parent and guardian one that says the family and their account are gone and the
children's devices are no longer protected. The addresses are read before the deletion, kept in memory only and used
once the rows are gone. The answer waits for no mail, and a mail that fails is logged without its address and not
repeated.
**Mailed links (#789).** Every mail carries `APP_PUBLIC_URL` + a path, and the API serves the page behind each one
(`routes/linkPages.ts`, outside `/v1`): `GET /reset`, `GET /mfa/reset/confirm`, `GET /mfa/reset/cancel`,
`GET /invite/accept` and `GET /dashboard`. A `GET` changes nothing; each change is a `POST` to the same path from a
button on the page. The reset and MFA reset POSTs call the `/v1/auth` routes in-process and show the answer as a page.
The invitation link carries its own secret (256 random bits, only its SHA-256 kept, in Redis for the invite's 7
days), never `invite.id`: the inviter sees the id, and the page behind the link takes a password.
`POST /invite/accept` asks for the invited account's password (and authenticator code when MFA is on) with
`checkReauth`, then runs `acceptInvite`, the function `POST /v1/family/invites/:id/accept` also runs. Accepting needs a
confirmed address: the page's secret, sent by mail alone, confirms it together with the password; the route refuses
with `email_verification_required`. Only the owner's `GET /v1/family/invites` lists invitations. The page is
the same for every live invitation, whether or not the address has an account or uses MFA, and every refusal (no
account, wrong password, wrong or missing code) is one page with one status, after one password verification. The
pages follow the same header rules as the deletion pages above (plus `X-Frame-Options: DENY`), and render nothing a
user supplied.
Alerts carry **no coordinates**: a geofence alert names the fence (`metadata.geofenceId` and `label`),
because alert rows sit outside the retention job and exact positions there would outlive the 30-day
location window. Migration `0022` scrubs the coordinates written before #242.

**Without a lost authenticator (#2400, ADR-0052 second amendment).** An only parent with an authenticator, no recovery code and no
paired child device can ask for the deletion on the same page with the link and the password. It waits 14 days, is not offered within
14 days after a change of the account or the family, and ends (`ended_used`) with the first request of a live session of that parent.

## AI alerts pipeline (§12.6)

`POST /v1/alerts/internal` (HMAC-signed by ai-engine) → persist Alert →
`publishFamilyEvent(familyId, {type:"alert", payload})` → also enqueue push
(FCM for Android parent app, APNs for iOS).

## Device command wake (§319, roadmap 1.5)

`enqueueDeviceCommand` is the single funnel every command producer goes through (controls, rules,
auth, devices). After the row is committed and the Redis `device:<id>:commands` publish is attempted,
it fires **one detached wake** to that device's `Device.pushToken`:

- payload `{ "w": "1" }` and nothing else — no command type, payload or ids. Google never sees
  command content (`show_reset_code` carries a parent's reset code; `locate_now` carries the timing of
  a family's day), and a stale or misdirected token leaks nothing;
- **data-only**: no `notification` block, so the OS displays nothing; `android.priority: "HIGH"` and
  `collapse_key: "wake"`, so ten commands in a second cost one wake;
- the agent answers by draining `GET /v1/devices/:id/commands` on its own authenticated channel, so
  poll and push share one code path and one set of idempotent acks (`apps/child-android`,
  `PushWakeHandler`);
- **fire-and-forget**: the promise is detached, so a slow or failed Google round trip never delays or
  fails a parent's command;
- a token the provider reports invalid (`UNREGISTERED` / 404 / `INVALID_ARGUMENT`) is cleared from the
  row — the only place a device token is ever removed — but **only if the row still holds the token
  that failed** (`updateMany` with the token in the `where`). A blanket clear by id would erase a
  token that rotated while the send was in flight, and the agent then never re-uploads it because
  `PushTokenUploadPolicy` sees stored == uploaded: push to that phone would be dead, silently;
- with no provider configured (no `FCM_SERVICE_ACCOUNT_JSON`/`APNS_*`, i.e. push disabled) the send is
  skipped with one warn per process. Nothing is sent when push is disabled.
- **The literal is `{ "w": "1" }`, never a `type` field** (Claude's ruling, 2026-10-23). An agent
  built before the #322 client change reads `msg.data["type"] ?: return` and hands that value to
  `CommandDispatcher`, which would log "refusing unknown command type"; with `w` such an agent
  returns early and does nothing, so a wake is a no-op there too.
- **iOS is not designed (roadmap 3.9).** A background push needs `apns-push-type: background` and
  `apns-priority: 5`; the FCM `apns` block above sends priority 10 for the wake. Do not ship this
  APNs shape for iOS — the child agent is Android-only today.
- **Only `rules_updated` coalesces, so only it can skip a wake.** `COALESCED_TYPES` in
  `deviceCommands.ts` holds `rules_updated` alone. A second rule edit while one is still pending
  returns the existing row before the publish, so it sends no second wake. Every other type, `lock`
  included, gets its own row and its own wake; FCM folds a burst together on `collapse_key: wake`.
  This is deliberate. The payload is only `{ reason }`, and the agent fetches the current rules when
  it acts on the pending row, so the later edit is not lost. If the first wake was lost, that row
  waits for the next poll or for the next command's wake.


## Non-goals for this pass

- Real Twilio/Stripe integration (stub interfaces only).
- Actual ML model training (load from disk or use fallback classifier).
- iOS App Store / Play Store submission workflows.
- Billing/subscription enforcement (leave a `BillingProvider` interface).

## Tests that must exist (§11)

```
services/api/test/auth.test.ts                 # register, login, MFA stub
services/api/test/rules.test.ts                # rule CRUD + family isolation
services/api/test/geofence.test.ts             # haversine + enter/exit transition
services/ai-engine/tests/test_analyze.py       # known-bad samples classify correctly
apps/child-android/.../RuleRepositoryTest.kt
apps/parent-app/test/auth_provider_test.dart
packages/consent-sdk/test/sms-plus.test.ts
```

NOTE on TS test strategy: `pnpm test` must pass WITHOUT a live Postgres/Redis. Mock
`@prisma/client` and `ioredis` via vitest `vi.mock`; test route logic, zod validation,
requireFamily isolation, consent gate, and pure helpers (e.g. haversine) directly.
Fastify routes can be exercised with `app.inject` where practical.

---

## §2 Shared Types — DONE (do not modify)

`packages/shared-types/src/index.ts` exports: UUID, ISODate, Platform, DeviceStatus,
Family, Parent, Child, Device, RuleSet, ScreenTimeRule, WebFilterRule, AppRule, Routine,
LocationPing, Geofence, Alert, ConsentRecord (exact shapes as originally specified).

## §3 Backend API (`services/api`)

- prisma/schema.prisma — DONE (models: Family, Parent, Child, Device, RuleSet, LocationPing,
  Geofence, Alert, ConsentRecord).
- src/db.ts — DONE. src/server.ts — DONE (registers cors, jwt, rate-limit, websocket,
  routes under /v1/*, realtime gateway, GET /health).
- src/realtime/gateway.ts — DONE: WS auth via ?token= JWT, psubscribe `family:*:events`,
  exports `publishFamilyEvent(familyId, event)`.
- src/routes/auth.ts — DONE. `POST /register`, `/login`, `/logout`, `/logout-all`, `/token/refresh`,
  `/reset/request`, `/reset/confirm`, `/mfa/enroll`, `/mfa/verify`, (ADR-0023) `/mfa/recovery-codes`
  and `/mfa/recover`, and (ADR-0031) `/mfa/reset/request`, `/mfa/reset/confirm`, `/mfa/reset/witness`,
  `/mfa/reset/approve`, `/mfa/reset/cancel`, `/mfa/reset/complete`, and the two read-only routes
  `/mfa/reset/status` and `GET /mfa/reset/pending`. See "MFA and account recovery"
  below for the second-factor contract.
- src/routes/family.ts — GENERATE THIS:
    GET /me; POST /children (428 without active consent); GET/PATCH/DELETE /children/:id
    (PATCH needs the `rules` permission — owner always passes, a co-parent or guardian without it gets
    `403 permission_required` — because `birthYear` sets the age risk scoring uses: plan 2.7 F3,
    Claude, #329; DELETE = GDPR erasure cascade — ADR-0013: every child-scoped table in one transaction,
    response carries `deletedDevices` + per-table `rows`, each device token revoked as on unpair);
    POST /children/:id/consent; GET /children/:id/consent (active status + `records` history,
    revoked/expired included); POST /children/:id/consent/revoke (ADR-0008); GET /export
    (GDPR export; simplest: JSON download is acceptable
    — leave NOTE).
- src/routes/reports.ts — GET /activity, GET /summary, GET /wellbeing/:childId; Phase 2c (ADR-0013):
    GET /usage?childId&days=1..366 (per-UTC-day series from `AppUsageDaily`, per-app split, zeros for
    empty days; `minutes` is the device-reported total when any device sent one, else the per-app sum)
    and GET /web?childId&days=1..90&limit&blocked=true|false&domain (browsing history from `WebVisit`).
    Nightly job `src/jobs/usageRollup.ts` reconciles yesterday from ActivityEvent and applies
    retention (`RETENTION_DAYS`, `LOCATION_RETENTION_DAYS`, `ROLLUP_RETENTION_DAYS`, `ALERT_RETENTION_DAYS`).
- src/routes/devices.ts — GENERATE THIS:
    POST /register; GET /; GET /:id (+last 24h telemetry summary); POST /:id/command
    (lock, unlock, ring, sos_clear — Redis pub/sub channel `device:${deviceId}:commands`);
    POST /:id/push-token (device JWT only, #319: `requireFamily` + role `device` +
    `requireOwnDevice`; body `{ token }`, 20–4096 characters, the same field and bounds as
    `POST /v1/me/push-token`; `204` with no body; one token, one device — the same token is cleared
    from every other device row in the same transaction; no parent may call it, permission or not:
    `403 device_role_required`);
    DELETE /:id; PLUS POST /:id/telemetry (used by UsageReporter and
    TelemetryUploader — aggregates of per-app minutes / url logs; device JWT only, plan 2.7 F2:
    a parent JWT is `403 device_role_required`, as on `/:id/activity` and `POST /:id/apps`); PLUS GET/POST /:id/apps
    (roadmap 3.4 — the installed-launchable-app inventory, §14.1a).
    Issue #221 (D1): `/telemetry` also accepts `locationGrant` (`background` | `while_in_use` |
    `none`), stored on `Device.locationGrant` together with `Device.locationGrantReportedAt`;
    `POST /:id/command {"command":"locate_now"}` answers
    `{ published: false, status: "failed", reason: "background_location_missing" | "location_permission_missing" }`
    at once when that stored state cannot support a background fix, with no device round trip. The
    refusal needs a **fresh** report — younger than `LOCATION_GRANT_MAX_AGE_MS` (20 minutes, one
    telemetry period plus its flex) — because a stale grant tells the parent to fix something the
    child may already have fixed; a device that never reported, or whose report is old or undated,
    is queued so the phone answers with its own reason. The agent also uploads the grant immediately
    when it changes (pairing-screen resume and the permission callbacks), not only on the 15-minute
    tick.
    The agent polls `/commands?ack=1`, which declares it ack-capable: the server then re-offers a
    `delivered`-but-unacked row after 120 s, up to three attempts. Re-delivery is **at-least-once** —
    a `ring` whose ack POST failed rings again — which is the price of never leaving a row stuck at
    `delivered` because one ack was lost (issue #231).
    A computer may add `wait=1` (issue #2354, off unless `COMMAND_WAIT_MAX_OPEN` is set): with nothing to
    fetch, the question stays open for up to 50 s, until a command comes or the protection changes. That
    answer is always an empty list; the command comes with the next ordinary question, after every check.
    `X-Command-Wait: again` = ask once more now. `off`, no header or any other status = ask after `X-Poll-After`.
- src/routes/rules.ts — GENERATE THIS: GET /:childId; PUT /:childId (zod-validated upsert);
    PATCH /:childId (partial). On every update publish to Redis `child:${childId}:rules`.
    Validate bedtime/school windows do not overlap unless explicitly allowed.
- src/routes/alerts.ts — GENERATE THIS: GET / (paginated, filter childId/severity/category);
    POST /:id/ack; POST /internal (HMAC-signed, X-FamilyShield-Signature). On create:
    persist → publishFamilyEvent → enqueue push (stub provider is fine, NOTE).
- src/routes/location.ts — GENERATE THIS:
    POST /ping (device-authenticated); GET /:childId/latest; GET /:childId/history;
    GET /geofences/:childId; POST /geofences; DELETE /geofences/:id.
    Geofence evaluation: on each ping, haversine distance to all child geofences; on
    enter/exit transition raise Alert category "geofence".
    Geofence transition across a gap (issue #243): the upload is sorted by `timestamp` (a ping
    without one counts as received now) and the stored previous ping for the same device is merged
    in. The **newest** entry is "now"; the entry **just before it** is "before". **No previous
    ping** — first ping ever, or the 30-day location window deleted them all — with a **single-ping**
    upload makes this ping a **baseline**: no enter/exit alert and no school-routine nudge, because
    a child cannot arrive somewhere we never knew they were. With no previous ping but two or more
    upload pings, "before" is the second-newest of them — a real transition, not a baseline. An
    upload whose newest ping is **not newer** than the stored previous (`latest.ts <= previous.ts`)
    is not evaluated at all: nothing new happened. A previous position **at any age** is compared
    as usual, so a phone off at home overnight and on at school in the morning still gives both true
    alerts. When the gap between "before" and "now" is **more than 6 h**, the alert body names it
    (`Entered School (geofence "School", 200 m radius). No location for 14 h before this.`) and
    `metadata.gapMinutes` carries the number — **no coordinates**, per the alert rule above. A dense
    buffered batch therefore claims no quiet period by itself, and a hole *inside* a batch is named
    by the age of the ping either side of it. Crossings earlier inside one long buffered upload are
    still collapsed to its last step: only the newest pair is judged. The pair is chosen by
    `pickTransitionPair()` and the transition itself decided by `geofenceTransition()` in
    `services/api/src/lib/geo.ts`.
    `routineId` is accepted and stored on a fence for compatibility, but it has **no effect** yet:
    nothing carries fence state to the agent, whose school rule is time-only. The create-fence
    dialog therefore offers no routine switch (issue #245) — a control that does nothing is worse
    than no control. A location-conditioned routine is a roadmap item, and any implementation must
    follow the rule above: location lives only in `LocationPing`, under its window.
- src/middleware/requireFamily.ts — GENERATE THIS: preHandler factory that loads the
  family-scoped resource by request param (child/device/geofence/alert), returns 403 when
  resource.familyId !== req.user.familyId, attaches resource to the request.
- scripts/seed.ts — GENERATE THIS: idempotent seed — Family "Demo Family" (US); parent
  demo@osratech.com / password resolved by `services/api/scripts/seed-password.ts` (local default; production needs `SEED_DEMO_PASSWORD` from `osra-staging/demo-password`); Child "Alex" born 2013 with valid
  ConsentRecord (sms_plus, US); Device "Pixel 7a" (android, pushToken "demo-token");
  default RuleSet (180 min daily, bedtime 21:00–07:00, blockedCategories [pornography,
  gambling], safeSearchEnforced true); geofences "Home" and "School"; three sample alerts
  (info/warning/critical). Running twice must not duplicate rows.
- Dockerfile — DONE. Package scripts: db:migrate = `prisma migrate deploy` (therefore a
  prisma/migrations/0001_init/migration.sql matching schema.prisma must be generated),
  db:seed = `tsx scripts/seed.ts`.

### MFA and account recovery (ADR-0023)

MFA is optional and off by default (ADR-0004). When it is on, the account has two things the parent
holds: the authenticator (TOTP) and, from the moment it is switched on, a set of ten one-time
recovery codes. The account also carries two separate facts (#183): **`mfaEnabled`** says a second
factor is required, **`mfaSecret`** says one is bound. A recovery removes the second and keeps the
first, so "MFA required, no authenticator bound" is a real state and not a password-only account.

| Surface | What it does | What it refuses |
|---|---|---|
| `POST /v1/auth/mfa/enroll` | mints a TOTP secret and its `otpauth://` URL. Needs the account password, and a current authenticator code too when one is set up (#894). The new secret waits 15 minutes for its first code and belongs to the session that asked; until then the old one alone counts | missing or wrong proof (`401 reauth_required`), more than 20 wrong ones in a minute (`429 too_many_attempts`) |
| `POST /v1/auth/mfa/verify` | accepts the waiting secret, enables MFA, revokes every session, and **returns ten recovery codes — the only time the plaintext exists** | a wrong TOTP (`401 invalid_code`), a verify with no waiting secret (`400 mfa_not_enrolled`) |
| `POST /v1/auth/mfa/recovery-codes` | issues/replaces the batch and returns the new ten codes; needs the same proof as `/mfa/enroll`, and wrong ones count together | the same as `/mfa/enroll` |
| `POST /v1/auth/mfa/recover` | takes `{email, password, code}`; clears `mfaSecret` but **keeps `mfaEnabled`** (the policy outlives the factor, #183), spends the code, deletes the rest of the batch, revokes every session, emails a notice, and returns `{recoveryToken}` | everything else with the same `401 {"error":"invalid_recovery"}` — unknown address, wrong password, wrong/spent code, MFA not enabled |
| `POST /v1/auth/mfa/enroll` + `/verify` with `mfa_recovery` | the 15-minute recovery token re-enrols and re-verifies | once a new batch of unused codes exists (a completed recovery), and every other route (`401 unauthorized`) |
| `POST /v1/auth/login` on a recovered account | — | `401 {"error":"mfa_reenroll_required"}` for the correct password alone: no session, no refresh token, no recovery token. The recovery token is the only way back in |

Code format: 16 Crockford base32 characters (80 bits), no `I`, `L`, `O`, `U`, displayed
`XXXX-XXXX-XXXX-XXXX`. Normalisation before hashing: uppercase, separators stripped, `I`/`L` read as
`1` and `O` as `0`. Storage: `ParentMfaRecoveryCode.codeHash` = SHA-256 of the normalised code; the
plaintext is never stored, logged or returned a second time. One-time use is the
`updateMany({where:{id, usedAt:null}})` count, so two concurrent requests cannot both spend a code;
a successful recovery deletes the remaining rows. A parent who loses the codes and the authenticator
uses the witness reset below (ADR-0031); `/reset/confirm` deliberately does **not** clear MFA, and no
route other than `/mfa/recover` and `/mfa/reset/complete` can.

The recovery token is not a session: `{sub, purpose:"mfa_recovery", jti}`, 15 minutes, backed by
Redis `mfa:recovery:<jti>` → parentId (deleted on a successful verify), no `familyId` and no `role`.
`requireJwt` still rejects every `purpose` token (#146/#147); only the two enrolment routes use
`requireParentOrMfaRecovery`. The parent app has no MFA screen yet, so the codes are reachable only
through the API today — the Flutter work is a follow-up, not part of this contract.

### MFA reset with a family witness (ADR-0031)

For a parent who has lost the authenticator **and** every recovery code. Four factors, in order:
the account password, the account's mailbox (a single-use 30-minute link), a family witness, then a
72-hour window. There is no operator, no admin route and no support role — nobody can clear a second
factor by hand.

| State | Event | Next state |
|---|---|---|
| — | `POST /mfa/reset/request` (password, a witness exists) | `requested` |
| — | `request` with no paired device and no other owner/co-parent | refused `409 no_witness`, nothing stored |
| `requested` | `POST /mfa/reset/confirm` (the mailbox link, single use) | `mailbox_confirmed` (and only now a `show_reset_code` command per paired device) |
| `requested` / `mailbox_confirmed` | a new `request` from the same parent | the old row `expired` (`outcomeAt` = now, its code payloads cleared) and a new `requested` row; the superseded attempt still counts |
| `witness_passed` | a new `request` from the same parent | refused `409 reset_already_pending` |
| `requested` / `mailbox_confirmed` / `witness_passed` | a successful `POST /login` by that parent, or they accept an invitation to another family | `cancelled_by_signin` (its code payloads cleared) |
| any of those three | the cancel link | `cancelled_by_link` |
| any of those three | another `owner`/`co-parent` cancels from their app | `cancelled_by_parent` |
| `mailbox_confirmed` | 8-digit code accepted, or an owner/co-parent approves | `witness_passed` (every session revoked; `windowEndsAt` = now + 72 h) |
| `mailbox_confirmed` | five wrong codes | `too_many_attempts` |
| `mailbox_confirmed` | 24 h after the mailbox confirmation without a witness | `expired` |
| `requested` | 24 h without the mailbox click | `expired` |
| `witness_passed` | `POST /mfa/reset/complete` before `windowEndsAt` | refused `409 window_open`, nothing changes |
| `witness_passed` | `POST /mfa/reset/complete` after `windowEndsAt` | `completed` and the ADR-0023 recovery token |
| `witness_passed` | seven days after `windowEndsAt` without `complete` | `expired` |

| Surface | What it does | What it refuses |
|---|---|---|
| `POST /v1/auth/mfa/reset/request` | `{email, password}`; same rate limit and the same `401 invalid_credentials` as `/login`; three per 30 days, counted over every row including superseded ones; supersedes this parent's own `requested`/`mailbox_confirmed` request | `409 mfa_not_enabled` (nothing to reset), `409 no_witness` (claim 7), `409 reset_already_pending` (a `witness_passed` request), `429 reset_limit_reached` |
| `POST /v1/auth/mfa/reset/confirm` | `{token}` from the mailbox; single use, 30 minutes; sends `show_reset_code` to every paired device of the family, one 8-digit code valid 10 minutes, stored only as SHA-256 | `401 invalid_or_expired_token` (spent/unknown/wrong purpose), `409 request_not_open` |
| `POST /v1/auth/mfa/reset/witness` | `{requestId, code}`, no session needed; passing revokes the parent's sessions (session version +1) | `401 invalid_witness`, `401 too_many_attempts` on the fifth wrong code, `409 request_not_open` |
| `POST /v1/auth/mfa/reset/approve` | `{requestId}` from another `owner`/`co-parent` of the same family; same revocation and window as the device code | `403 role_not_allowed` (guardian), `403 forbidden` (another family, or the subject), `409 request_not_open` |
| `POST /v1/auth/mfa/reset/cancel` | `{token}` (the link, no sign-in) or `{requestId}` with a session from another `owner`/`co-parent`; idempotent | `401 invalid_or_expired_token`, `401 unauthorized`, `403` for a guardian/stranger |
| `POST /v1/auth/mfa/reset/complete` | `{email, password, requestId}` after `windowEndsAt`; runs ADR-0023's sequence (recovery-token record, revoke all, one transaction that clears `mfaSecret` and deletes the codes, sign the 15-minute token) and returns `{recoveryToken}` | `409 window_open`, `409 witness_required`, `409 request_cancelled`, `409 request_expired`, `409 too_many_attempts`, `409 request_completed`, `404 request_not_found`, `401 invalid_credentials` |
| `POST /v1/auth/mfa/reset/status` | `{email, password, requestId}`; the requester reads their **own** request. Same 20/min bucket, the same unknown-address timing path, the same `401 invalid_credentials` and the same `404 request_not_found` as `/complete`. **Writes nothing** (ADR-0031 amendment 2026-10-23) | `401 invalid_credentials`, `404 request_not_found` (no such id *and* another parent's id, one answer) |
| `GET /v1/auth/mfa/reset/pending` | A live session from an `owner` or `co-parent` of the family; lists the family's requests in `mailbox_confirmed` or `witness_passed` whose `parentId` is not the caller's, with the requester's `displayName` and role. Read-only | `401 unauthorized`, `403 role_not_allowed` (a `guardian`) |

The two reads are ADR-0031 decision 8's read for "the parent it is about" and the approval prompt's
lookup, added by the 2026-10-23 amendment. Field lists, exactly:

- `POST /mfa/reset/status` → `{requestId, state, createdAt, emailConfirmedAt, mailboxLinkExpiresAt,
  witnessDeadline, codeExpiresAt, attemptsRemaining, witnessKind, witnessAt, windowEndsAt, outcomeAt}`.
  A field that does not apply to the current state is `null`: `mailboxLinkExpiresAt` is `createdAt` +
  30 min while `requested`; `witnessDeadline` is `emailConfirmedAt` + 24 h and `attemptsRemaining` is
  5 − `failedCodeAttempts` while `mailbox_confirmed`; `codeExpiresAt` is the live code's deadline,
  `null` once the code is spent. Never `codeHash`, the plaintext code, `witnessRef`, a device id or
  anything about another parent.
- `GET /mfa/reset/pending` → `{requests: [{requestId, state, requester: {parentId, displayName, role},
  createdAt, emailConfirmedAt, witnessDeadline, windowEndsAt}]}`. The requester's **email is not
  returned**, and neither is `witnessRef`.

Both routes write nothing: `status` is not a sign-in, so it does not cancel the request (decision 3
needs the authenticator for that), and neither read revokes a session, acks a command or touches a
`MfaResetRequest` row. The requester still has no in-app cancel (amendment 2026-10-23, item 3).

`MfaResetRequest` holds one row per request: `parentId`, `familyId`, `state`, `createdAt`,
`emailConfirmedAt`, `witnessKind` (`device` | `parent`), `witnessRef`, `witnessAt`, `windowEndsAt`,
`failedCodeAttempts`, `codeHash` (SHA-256 only), `codeExpiresAt`, `completedAt`, `cancelledReason`,
`outcomeAt`. `witnessRef` is the approving parent's id for a `parent` witness and `null` for a
`device` witness, because one code goes to every paired device and no single device can be named
(ADR-0031 amendment 2026-10-22). No IP address, user agent or free text; timestamps are written once
and the outcome is written once. `src/jobs/mfaResetExpiry.ts` expires the two 24-hour deadlines and the
seven-day post-window deadline, clears the plaintext from expired `show_reset_code` payloads, and
deletes rows 12 months after `outcomeAt`.

Not built in the API change that introduced this: the emails and push messages, the 24-hour reminder, the
parent-app screens and the Android `show_reset_code` screen. The two screens are built since (the two
paragraphs below), and so are the emails with the reminder (#2397, `src/lib/mfaResetNotices.ts`); the push
messages and the 12-month history read are not. Decision 8's read
is built in the two forms above: the requester's own request (`POST /mfa/reset/status`) and the family's
open ones for an `owner`/`co-parent` (`GET /mfa/reset/pending`); the 12-month history read is still not
built (amendment 2026-10-23, item 4).

The Android `show_reset_code` screen ships in `apps/child-android` (`commands/ResetCodeActivity.kt`): a
safe-direction full-screen notice naming the parent (generic copy when the payload carries no name), the
8-digit code grouped `1234 5678` and set `TextDirection.Ltr` so an RTL paragraph cannot swap its halves,
the payload's own `expiresAt` on screen as a plural resource, a notification that never carries the code
for a locked phone or a device with no background-launch path, its own task affinity so Close returns to
the previous app, and an ack deferred until the notice ends so a withdrawal can still reach the device.

Parent-app half (`feat/297-reset-parent-ui`, 2026-10-23): the four screens exist under
`apps/parent-app/lib/features/auth/` — the request (email + password), the waiting state (stage, next
step, cancel, and the `complete` step once the window ends), the 8-digit witness entry and the
co-parent approval prompt — with the client in `lib/api/mfa_reset_api.dart`. With the two read routes
wired in (`feat/297-wire-read-routes`, 2026-10-23), the waiting screen keeps the request id and the
address in secure storage (never the password), asks for the password once after a restart and
rebuilds the stage from `/status`; a `404 request_not_found` clears the saved id and offers a fresh
start, and a terminal state says what happened next. A deadline that has run out — the mailbox link (plus the 10
minutes a last-second code can still live), the device code, or, with no paired device, the 24-hour
approval deadline — also replaces the code entry with "start a new request",
because the API keeps the row in `requested`/`mailbox_confirmed` until the 24-hour sweep and a new
request supersedes it; the 72-hour window never offers that, since `/request` answers
`409 reset_already_pending` there (review of #314). Inside those 10 minutes the deadline line says when the
link expired and that a code from a link opened before then works for 10 minutes after it was opened,
instead of a past "valid until" (review of #314). The dashboard and Settings read `/pending`, so
the approval prompt names the requester with `displayName` and role and no longer depends on a deep
link; the deep link itself carries only `requestId` and looks name, role and state up in `/pending`,
so a crafted URL cannot name the requester or pass `witness_passed` to hide Approve; a guardian's
`403` shows nothing. Two surfaces still stay limited by the API: **`witnessKind` is `null` until the
witness passes** — but `codeExpiresAt` is not, so a resumed `mailbox_confirmed` with no `codeExpiresAt`
had no paired device, a co-parent is the only remaining witness, and the screen offers no code entry
(it names the 24-hour approval deadline instead); with a code, both witnesses stay possible and the
wording keeps both; and **no notification carries the request id to a co-parent's app yet**
(decision 4's templates are unbuilt), so the banner and the settings entry are how they find out. The
templates, the 24-hour reminder and the audit route remain unbuilt; the Android `show_reset_code`
screen is built (the paragraph above).

## §4 AI Engine (`services/ai-engine`)

- app.py, requirements.txt, Dockerfile — DONE.
- model.py — GENERATE THIS: `analyze_text(text, context, child_age)`:
    1. Loads fine-tuned DistilBERT from MODEL_PATH env var (lazy singleton, torch.no_grad()).
    2. Multi-label probabilities for ["cyberbullying","self_harm","grooming","violence",
       "sexual_content","substance_use","hate_speech","safe"].
    3. Rules layer: regex for known grooming phrases, phone numbers, meeting requests.
    4. Severity: >=0.85 critical, >=0.6 warning, else info.
    5. flagged = severity in (warning, critical).
    6. explanation references top-2 categories.
    Fallback keyword classifier when model files are missing (dev mode). IMPORTANT: torch /
    transformers imports must be lazy (inside the loader) so the module imports and tests run
    on machines without them (e.g. Python 3.13). Tests in tests/test_analyze.py must exercise
    the fallback path and pass without torch/fastapi installed.

## §5 Android Child Agent (`apps/child-android`)

DONE: app/build.gradle.kts, AndroidManifest.xml, res/xml/accessibility_config.xml,
AccessibilityMonitorService.kt, FirebaseMessagingSvc.kt, BootReceiver.kt.
TODOs inside DONE files: BootReceiver → schedule RuleRepository sync + UsageReporter WorkManager jobs.
(#319): the agent registers its own FCM token on `POST /v1/devices/:id/push-token`, body `{ token }`
(the shape is in the `devices.ts` routes above). The route is device-only since #319, so the device
JWT that holds the token is its only caller — a parent is refused `403 device_role_required` — and a
token minted before pairing is re-published by `CommandPoller.pollOnce` — through `CommandPollWorker`
on its 15-minute tick and through the push wake when one arrives — governed by
`PushTokenUploadPolicy` (client half of #319, #322). The
server half lands first; the client half is a separate PR, so the API's own PR ships no Android
change.

GENERATE THIS:
- data/RuleRepository.kt — persists latest RuleSet locally (DataStore, JSON); subscribes to
  FCM topic `child:<childId>:rules`; `evaluate(packageId): Decision` using routine windows,
  app rules, daily counters, bedtime/school hours; Decision = ALLOW/BLOCK/TIME_LIMIT_REACHED;
  counters reset at local midnight (WorkManager); thread-safe (Mutex).
- enforcement/AppBlocker.kt — showBlockScreen(pkg) / showTimeLimitScreen(pkg): full-screen
  BlockActivity; "Request access" posts /v1/alerts/internal category "app_blocked"; debounce
  2s per pkg; ignore own overlay package.
- services/LocationService.kt — foreground service, FusedLocationProviderClient,
  PRIORITY_BALANCED_POWER_ACCURACY; adaptive interval (5 min stationary / 30 s moving >5 m/s);
  batch POST /v1/location/ping every 60 s; Room DB for unsent pings; high-priority
  notification.
- telemetry/UsageReporter.kt — recordForeground(pkg, ts) → Room; WorkManager every 15 min
  aggregates per-app minutes/total/unlocks; POST /v1/devices/:id/telemetry; UsageStatsManager
  backfill.
- commands/CommandDispatcher.kt — handle: lock, unlock, ring, sos_clear, rules_updated,
  locate_now.

Also needed to compile (not in spec, create following conventions): FamilyShieldApp
(@HiltAndroidApp Application), BlockActivity, Room DB classes, Retrofit API interfaces,
Hilt modules, res/values/strings.xml (accessibility_description, app_name), root
settings.gradle.kts + build.gradle.kts. Test: RuleRepositoryTest.kt (JUnit; exercise
evaluate() logic — pure JVM tests must not need Android framework: put evaluation logic in a
plain Kotlin class where possible).

## §6 iOS Child Agent (`apps/child-ios`)

Package.swift — DONE (SwiftPM library + test target, iOS 16).
GENERATE THIS:
- ScreenTimeController.swift — Screen Time API: requestAuthorization(for: .child);
  applyBlockedApps via ManagedSettingsStore().shield.applications; applyWebFilter;
  scheduleBedtime via DeviceActivityCenter + DeviceActivitySchedule; guards non-authorized.
- ShieldConfiguration.swift — ShieldConfigurationDataSource: title "Blocked by FamilyShield",
  subtitle w/ rule reason, primary "Ask parent", secondary "OK"; secondary action dismisses
  shield + logs request to API.
- DeviceActivityMonitor.swift — DeviceActivityMonitor subclass: eventDidReachThreshold →
  alert (category "screen_time_exceeded"); intervalDidStart/End apply/clear bedtime shields;
  one DeviceActivityName per routine ID.

## §7 Parent App (`apps/parent-app`, Flutter)

DONE: pubspec.yaml, lib/main.dart, lib/app.dart (GoRouter routes: /login, /,
/child/:id, /child/:id/rules, /alerts, /map; redirect on auth state), lib/api/client.dart
(Dio + secure-storage JWT interceptor; API_BASE via --dart-define, default http://10.0.2.2:3000).

GENERATE THIS:
- providers/auth_provider.dart — AuthState + AuthNotifier (StateNotifier): login, register,
  logout, bootstrap (GET /v1/family/me with existing token); global authProvider.
- features/auth/login_screen.dart — email/password, Sign in → authProvider.login, link to
  registration.
- features/dashboard/dashboard_screen.dart — AppBar + alerts badge (GET /v1/alerts?ack=false);
  grid of child cards (avatar, name, device status pill, battery, location snippet, screen
  time bar); pull-to-refresh; FAB "Add child" (consent-first flow).
- features/children/child_detail_screen.dart — tabs Overview/Apps/Location/Alerts; "Edit
  rules" → /child/:id/rules.
- features/rules/rules_editor_screen.dart — tabs: Screen time (sliders + bedtime pickers),
  Web filter (categories + allow/block lists), Apps (allow/block/time-limit segmented),
  Routines; Save → PUT /v1/rules/:childId, invalidate rulesProvider.
- features/map/family_map_screen.dart — GoogleMap markers per child colored by status;
  geofence circles; marker tap → bottom sheet (last update, address, Ring/Lock buttons);
  WebSocket /v1/ws live updates.
- features/alerts/alerts_screen.dart — infinite scroll grouped by day; severity colors;
  swipe-to-ack (POST /v1/alerts/:id/ack); detail view per category.
- test/auth_provider_test.dart — must pass under `flutter test` (mock Dio layer; do not
  hit network).

Additional providers (familyProvider, rulesProvider, alertsProvider, locationProvider,
wsProvider) should live in lib/providers/ and use the ApiClient from lib/api/client.dart.

## §8 Desktop Agent (`apps/agent-desktop`, C# .NET 10)

DONE: FamilyShield.Agent.csproj (Worker SDK, net10.0-windows; refs: Hosting, Http,
Microsoft.Data.Sqlite, System.Reactive), Program.cs (registers
ApiClient HttpClient + hosted services WebFilterService, ProcessMonitor, ScreenTimeEnforcer,
RuleSyncService, TelemetryUploader; singleton LocalRuleStore).

GENERATE THIS (all under Services/, plus ApiClient):
- ApiClient.cs — typed HttpClient w/ device JWT: PostTelemetry, GetRules, PostAlert,
  GetCommands.
- LocalRuleStore.cs — SQLite: tables ruleset (single-row JSON), blocklist_categories,
  blocklist_domains, app_usage (per-day per-process minutes), url_log; ShouldBlock(host,url);
  MinutesUsedToday(processName); Sync(RuleSet).
- WebFilter/ — a DNS resolver on 127.0.0.1 and ::1 for the whole computer, with a firewall rule and browser policies
  (#624, ADR-0083). It replaced the first version's local proxy.
- ProcessMonitor.cs — poll processes every 5 s; match AppRules; kill or topmost overlay;
  foreground window title via GetForegroundWindow/GetWindowText.
- ScreenTimeEnforcer.cs — daily counters from LocalRuleStore; limit reached → topmost
  full-screen overlay; bedtime → LockWorkStation() P/Invoke.
- RuleSyncService.cs — poll GET /v1/rules/:childId every 60 s → LocalRuleStore.Sync();
  also GET /v1/devices/:id/commands dispatch.
- TelemetryUploader.cs — every 5 min POST url_log + app_usage batches to
  /v1/devices/:id/telemetry; mark uploaded.

NOTE: keep everything compiling on net10.0-windows; WPF overlay may be replaced by a plain
topmost WinForms/blank window if simpler — simplest interpretation, leave NOTE.

## §9 Consent SDK (`packages/consent-sdk`)

DONE: package.json, src/index.ts (ConsentMethod, VerifiableParentalConsent,
ConsentProvider, requiredConsentAge), test/sms-plus.test.ts (age-matrix tests).
GENERATE THIS: src/sms-plus.ts — SMS+ (text-plus) VPC provider per COPPA: initiate() sends
6-digit SMS code (Twilio interface stubbed), challengeId = HMAC(code|childId|ts); verify()
requires code AND a second factor: (a) last-4 SSN, (b) signed consent PDF, or (c) credit-card
micro-charge stub; evidence persisted in ConsentRecord.evidence. Add further tests in
test/sms-plus.test.ts for challenge/verify round-trip (crypto via node:crypto only).

## §10 Crypto (`packages/crypto`)

GENERATE THIS: src/index.ts —
- generateFamilyKey(): 32-byte AES-256 key (base64)
- encryptForFamily(plaintext, key): AES-256-GCM, random IV → { iv, ciphertext, tag }
- decryptForFamily(payload, key)
- deriveDeviceKey(masterKey, deviceId): HKDF-SHA256
- hmacSign(body, secret): for /v1/internal endpoints (hex HMAC-SHA256)
Use node:crypto only. Add round-trip + HMAC tests (vitest) so `pnpm test` covers it.
NOTE: goal — sensitive telemetry encrypted at rest with the family key; server holds
ciphertext only.

## §12 Explicit instructions (priority order)

1. Fix all `// TODO: KIMI CODE` blocks in DONE files (they must compile).
2. Generate GENERATE THIS files; follow conventions; manifests must reflect any dep change.
3. Wire services: API paths match route TODOs; WS shape `{type, payload, ts}` on
   `family:${familyId}:events`; internal calls carry X-FamilyShield-Signature.
4. Data isolation via requireFamily + a cross-family 403 test.
5. Consent hard gate: create Child without active matching ConsentRecord → 428.
6. AI alerts pipeline: POST /v1/alerts/internal (HMAC) → persist → publishFamilyEvent →
   push enqueue (FCM/APNs stubs).
7. No new product features; simplest interpretation + NOTE.
8. One-line docstrings on public functions.
9. Every GENERATE THIS file ships ≥1 passing test.

## §13 Acceptance checklist

- [ ] docker compose up starts postgres, redis, api, ai-engine
- [ ] pnpm --filter api db:migrate && db:seed succeeds
- [ ] pnpm test passes across all TS packages
- [ ] pytest services/ai-engine passes
- [ ] ./gradlew :app:testDebugUnitTest passes
- [ ] flutter test passes
- [ ] dotnet build succeeds
- [ ] E2E: register → child+consent → device → PUT rules → agent sync → telemetry → alert
- [ ] Cross-family access test returns 403
- [ ] Missing-consent test returns 428


---

# §14 Test-release pass — device pairing + shareable builds (2026-09-14)

Goal: a tester-installable release for **Android (parent app + child agent) and Windows
(desktop agent)**; iOS is explicitly deferred. All agents must work without Firebase/FCM
(HTTP polling fallbacks) and against a **configurable server URL** (testers host the backend
on the owner's PC — LAN or tunnel).

## §14.1 Pairing contract (implemented in services/api)

```
POST /v1/devices/pair        (parent JWT + `devices` permission; requireFamily child, source body)
  body: { childId }
  → 201 { code: "<6 digits>", expiresAt: <ISO> }
  Storage: Redis key `pair:<code>` = JSON { childId, familyId }, TTL 600 s.
  Collision: regenerate on SET NX failure (max 5 tries).

POST /v1/devices/pair/claim  (NO auth; 10 a minute per address)
  body: { code, platform, model, osVersion, deviceName?, pushToken?, dataCleared? }
  → 202 { claimId, pollSecret, expiresAt }      (plan 2.7: the parent approves each new device)
  No device and no token yet. model/osVersion/deviceName: control and bidi characters stripped,
  64 characters at most; a model with nothing left → 400. A code holds one claim at a time:
  a second claim → 409 { error: "claim_pending" }. Unknown/expired code → 404
  { error: "invalid_or_expired_code" }. Consent missing → 428. `dataCleared: true` (#81): the phone
  found device admin active with no pairing and no parent PIN, which is what `pm clear` leaves.

GET  /v1/devices/pair/:code/claim               (parent JWT + `devices`, same family; else 404)
  → { status: "waiting" } | { status: "pending" | "approved" | "denied" | "paired", claimId,
      platform, model, deviceName, osVersion, dataCleared?, deviceId? }   — the parent's pairing screen, every 2 s
POST /v1/devices/pair/claims/:claimId/approve   (parent JWT + `devices`, same family; else 404)
POST /v1/devices/pair/claims/:claimId/deny      (same; Deny also deletes the code)
  → 200 { status }; 409 { error: "claim_not_pending" } once decided. Each writes a
  PairingDecision row (who, which child, the phone's cleaned name). Allow on a `dataCleared`
  claim also raises one `tamper` alert, metadata { type: "agent_data_cleared" }, keyed by the claim.

  Initial setup (#1127, ADR-0047): `Device.setupCompletedAt` is null until an authenticated telemetry
  report marks every required Android grant ready. For 30 minutes from `pairedAt`, only tamper types
  mapped to a currently missing grant are stored with `heldDuringSetup: true`; these rows return 201/200
  but are not published, pushed, listed, acknowledged or exported. SOS and unrelated tamper remain
  visible. Completion creates one `setup_complete` alert; poll/scheduler creates one `setup_incomplete`
  alert at 30 minutes. Existing paired devices are backfilled complete by migration 0046. The existing
  `dataCleared` alert remains visible and carries `alertBodyDataCleared` with the cleaned device model.

POST /v1/devices/pair/claims/:claimId/poll     (NO auth; the poll secret is the credential;
  body: { pollSecret }                           60 a minute per claim)
  → 202 { status: "pending" } | 410 { error: "claim_denied" } | 428 (consent withdrawn) |
    201 { device, token, childId, familyId, hmacSecret }  — after Allow, exactly once
  token = device JWT, claims { sub: deviceId, deviceId, childId, familyId, role: "device" },
  expiresIn "10y". The device row (lastSeen now) is created by this poll, never earlier, as
  **PENDING** (#790): `status: "offline"` and `pairedAt` null. It becomes the family's device — in
  `GET /v1/devices`, `GET /v1/family/me`, the export and the family's device counts — on the first
  request from it the API **accepts**, which sets `pairedAt` once (`middleware/pairedAt.ts`, one
  global `onResponse` hook; a 401, a 403 for another device's id or any other refusal does not).
  Until then it is absent from those reads and answers 404 to a parent's device reads; a pending row
  whose `lastSeen` is 30 minutes old is deleted by `jobs/pendingDevices.ts`, with nothing raised to
  the parent. Was: `status: "online"` at creation, which showed a phone whose first secret-proof was
  refused as a working device (found by the Mac seat on #779).
  An unknown claim, an expired one and a wrong secret are one answer, 404
  { error: "claim_not_found" }; the tenth wrong secret burns the claim and frees the code.
  Family/child ids come from the Redis payload, never from the client; only a sha256 of the poll
  secret is stored, and no device token or HMAC secret is ever written to Redis.
```

Device JWTs must work on existing agent endpoints: `GET /v1/rules/:childId` (its own child
only), `GET/POST /v1/devices/:id/commands`, `POST /v1/devices/:id/telemetry`,
`POST /v1/devices/:id/push-token`, `POST /v1/location/ping` (a device JWT or an HMAC signature; a
device JWT may ping only its own child and its own device id — 403 `cross_child_forbidden` /
`device_mismatch` otherwise). **Device-only since plan 2.7** (Claude, #329, 2026-10-23, findings F2
and F4): `POST /v1/devices/:id/telemetry`, `/:id/activity`, `/:id/apps` and `POST /v1/location/ping`
refuse every parent JWT — owner, co-parent or guardian, any permission — with
`403 device_role_required`, because data the child's phone reports must come from the phone. A
signature-valid JWT with any other role or
purpose (e.g. the password-reset token) is **401**: `jwtVerify()` proves the signature, not the
right to write location data (audit 2026-10-18). Parent-only endpoints keep requiring the parent
role (req.user.role !== "parent" → 403): enforce in requireAuth/requireFamily where missing.

Tests: extend services/api/test — pair → claim round-trip (201 + device row with correct
family), wrong code 404, expired code 404, parent-JWT endpoints reject device tokens (403),
agent endpoints accept device tokens.

## §14.1a Installed-app inventory (roadmap 3.4)

The child agent reports the launcher-visible apps so the parent can build an app rule from a real
label instead of typing a package id. This is an inventory, not usage: package id, launcher label,
system flag. Icons, minutes and launch counts are not part of the contract.

```
POST /v1/devices/:id/apps       (device JWT only; requireFamily device + role `device` +
                                 requireOwnDevice — a parent JWT is 403 device_role_required, plan 2.7 F2;
                                 active consent required — 428 when withdrawn)
  body: { version: 1,
          apps: [ { packageId, label, isSystem } ] }
  bounds: ≤ 500 apps; packageId 1..255 chars matching [A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*;
          label ≤ 100 chars (trimmed; blank falls back to packageId);
          duplicate packageIds collapse to the first occurrence.
  → 202 { accepted: true, count, version }
  Replace-wholesale: an app that is no longer installed disappears, and [] clears the list.

GET /v1/devices/:id/apps        (parent JWT + `rules` permission + family-scoped device)
  → 200 { deviceId, version: 1, reportedAt: <ISO> | null, count,
          apps: [ { packageId, label, isSystem } ] }
  `reportedAt` is null until the device has checked in once. Apps are ordered by label, then
  packageId. Another family → 403; a co-parent without `rules` → 403 permission_required.
```

The agent uploads on its existing 15-minute telemetry tick, and only when the list's fingerprint
changed or the last successful upload is older than 24 h. `DeviceApp` rows cascade with the device
and are deleted explicitly in the GDPR erasure cascade.

## §14.2 Android child agent

- `setup/PairingActivity.kt` (launcher, exported): fields server URL + pairing code +
  device name; on Pair → POST {base}/v1/devices/pair/claim; store {baseUrl, deviceJwt,
  deviceId, childId} in AgentSettings DataStore; then start LocationService + schedule
  workers (WorkScheduler.scheduleAll()) and finish with "Setup complete — enable the
  FamilyShield accessibility service" instructions. If already paired, jump straight to a
  status screen showing child name/id + "Re-pair" button.
- Dynamic base URL: OkHttp interceptor rewrites the host of every request to the stored
  baseUrl (Retrofit built with a placeholder base). Apply to existing ApiService.
- FCM-free operation (test builds have no google-services.json): RulesSyncWorker interval
  6 h → 60 min is NOT enough — add `CommandPollWorker` (every 60 s, network-constrained)
  hitting GET /v1/devices/:id/commands with the device JWT and dispatching via
  CommandDispatcher; make RulesSyncWorker periodic at 60 min AND trigger an immediate
  refresh after pairing. Keep FCM receivers (harmless when FCM is absent).
- Command outcome ack (issue #231): after a command from the poll runs, the agent POSTs
  `/v1/devices/:id/commands/:commandId/ack` with `{status: "ok"}` when the effect is observable —
  for `locate_now`, only once a fix exists **and** the ping upload succeeded — or `{status: "failed",
  detail: {reason}}` when the handler refused or threw. `ok` never means merely "the message
  arrived"; a lost ack, and a `locate_now` whose flush failed, are logged and not retried, so the row
  stays `delivered` and the 120 s re-offer retries the command. Refusal reasons
  (`EnforceabilityPolicy`, review of #231; free-form strings stored in the row's `result.reason`),
  plus the `unlock`/`resume` outcome, which is not a refusal:
  - `lock_screen_unavailable` — `lock`/`pause`: no path can show the screen (overlay permission off,
    accessibility service not bound, and for `lock` `lockNow()` false). A successful lock/pause
    carries `detail.via = keyguard|overlay|accessibility` so the parent can tell which path applied.
    `LockState` is written even on the refusal, so a later grant applies the pending lock.
  - `unlock`/`resume` always ack `ok`, with `detail.screen = dismissed|not_showing` (#233 review).
    `dismissed`: the lock/pause screen was up, so the dismiss launch is allowed — our own visible
    window is what lets Android start `LockActivity` from the background — and the screen is gone.
    `not_showing`: nothing of ours was on screen, so there was nothing to take down and **no launch
    is made**; a blind launch only creates a blocked activity record whose replayed `MODE_UNLOCK`
    can cancel a later lock. `LockState` is cleared before the decision either way, and there is no
    keyguard path (unlock never calls `lockNow()`).
  - `web_filter_not_set_up` — `pause_internet` with no VPN consent, or with the stored consent but
    the OS no longer allowing the tunnel; the sinkhole did not start, so packets still flow. The
    paused state is persisted and applies once the filter is set up.
  - `unsupported_command` — a command type this agent version does not implement.
  - `invalid_payload` — `bonus_time`/`wind_down` without parseable finite `minutes` in 1..240.
  - ADR-0031 `show_reset_code`: a safe-direction full-screen notice (`commands/ResetCodeActivity.kt`)
    names the payload's `parentName` (or uses generic copy when it is blank — the name is not part of
    the credential), shows the 8-digit `code` grouped `1234 5678` and set `TextDirection.Ltr`, and
    reads its validity from the payload's `expiresAt` as a plural resource. Rejections are
    `missing_request_id`, `missing_code`, `malformed_code`, `missing_expires_at`,
    `malformed_expires_at`, `reset_code_expired` (an `expiresAt` at or before now) and
    `reset_code_screen_unavailable` (the overlay app-op and the accessibility service cannot exempt
    the background launch **and** notifications are unavailable). A notification that never carries
    the code is posted alongside, because it needs no background-launch exemption and is what a
    locked phone shows. The ack is **deferred** while the notice is up — the row stays `delivered` so
    the API's payload clear (`payload = {}`) still arrives on the 120-second redelivery and closes the
    notice — and ends `ok` with `detail.screen = expired|dismissed` from
    `CommandDispatcher.ackResetCode`, or `withdrawn` when the dispatcher clears it; a code replaced by
    a newer one is acked `superseded`. Acking at display would clear the plaintext before the parent
    read it and stop the withdrawal signal; the API's ack semantics are unchanged.
- Signing: sign the release build with the debug key so the APK is installable:
  `signingConfig = signingConfigs.getByName("debug")` in the release build type.
- Build artifact: `gradlew :app:assembleRelease` → copy
  app/build/outputs/apk/release/app-release.apk to C:\KARIM\familyshield\dist\FamilyShield-ChildAgent.apk
- Keep `// NOTE:` on the dev-HMAC fallback (pairing supersedes it).

## §14.3 Windows desktop agent

- Replace env-var identity with `AgentConfig` (JSON file `agent.config.json` beside the
  exe, path from AppContext.BaseDirectory; env vars remain as overrides): { apiBase,
  deviceJwt, deviceId, childId }. ApiClient base address + token come from AgentConfig.
- First run (no config): the tray program shows a WinForms dialog for the pairing code and the PIN and
  hands both to `OSRA Service`, which calls POST /v1/devices/pair/claim, writes the config and starts the
  protection. Only the service reads the config; the tray program asks it about a PIN (ADR-0093).
- RuleSyncService/TelemetryUploader/ProcessMonitor read ids from AgentConfig instead of
  env (keep env override). Verify `dotnet build` + the xunit tests still pass.

## §14.4 Parent app (Flutter)

- Server URL: a "Server" field on the login screen (defaults to the API_BASE define),
  persisted with shared_preferences; applied at startup AND at login by setting
  `api.raw.options.baseUrl` (client.dart stays untouched). wsProvider must derive its URL
  from the runtime dio base (read apiClientProvider.raw.options.baseUrl), not the const.
- Pair a device: button on the child detail Overview tab → POST /v1/devices/pair →
  full-screen `PairingQrScreen` (`apps/parent-app/lib/features/pairing/`) showing the code as
  a QR, the same 6-digit code in large type, copy and Regenerate actions, and a countdown to
  the server-supplied `expiresAt` (TTL 600 s, `services/api/src/routes/devices.ts`); at zero
  the QR/code are hidden and copy is disabled until Regenerate. The typed-code path is
  unchanged. `familyProvider` is invalidated on return so a newly claimed device appears.
  The QR carries a versioned payload, encoded/decoded by pure Dart
  `pair_qr_payload.dart`:
  ```
  osra://pair?v=1&code=<6 digits>&host=<API base URL, percent-encoded>
  ```
  `host` is the parent app's runtime API base (`api.raw.options.baseUrl`), so the scanner
  learns the server as well as the code. Decoders must reject unknown `v` and non-http(s)
  hosts. The child agent consumes the same payload: `PairQrScanActivity`
  (`apps/child-android/.../setup/`) reads the QR with CameraX and the bundled ML Kit model,
  returns the raw string, and pure-Kotlin `PairQrPayload` applies the same rules (v1 only,
  six digits, absolute http(s) host with no query or fragment). A scan fills the server and
  code fields, shows the host and a masked code, and pairs only after an explicit
  **Confirm and pair**; a denied camera or a refused code returns to the typed form with the
  reason. The typed-code path is unchanged.
- Build artifact: `flutter build apk --release` (debug-signed, installable) → copy
  build\app\outputs\flutter-apk\app-release.apk to
  C:\KARIM\familyshield\dist\FamilyShield-Parent.apk

## §14.5 Definition of done

- `pnpm --filter api vitest run` green with the new pairing tests.
- `gradlew :app:assembleRelease` succeeds; APK copied to dist/.
- `flutter test` still green; `flutter build apk --release` succeeds; APK in dist/.
- `dotnet build` + xunit tests green.
- Live re-run of scripts/e2e.mjs (backend up) still 32/32, plus a manual pairing
  round-trip: pair → claim with curl (device JWT) → GET rules with that token (200).


## §15 Family plan entitlement (ADR-0041 D1/D3, #619)

`family_purchases` stores a purchase's family, source, product, SHA-256 store-reference hash, status,
finite expiry, renewal flag, last effective verification and cause. `(source, store_ref)` is unique;
the raw store reference is never persisted or logged. Store changes are idempotent by effective time
and cannot rebind a purchase to another family. `ended_at` records only the first transition into a
revoking state; later verification cannot move that end forward. Serialization conflicts
retry the whole transaction, up to six attempts with random, growing waits; after that the route answers 503.
`Family.storeAccountId` is random 128-bit hex, created
on first use, stable, and removed with the family and its purchase rows on erasure.

```
GET /v1/family/entitlement        (parent JWT; current family membership checked)
  → { plan, status, until, auto_renews, source, manage_on, service, pauses_at, resumed_at }
  owner only: also { store_account_id }

status: active | grace | pending | on_hold | paused | ended | none.
No plan: { plan: null, status: "none" or "ended", until: null, auto_renews: false, source: null, manage_on: null }.
Payment not through: { plan: null, status: "pending", "on_hold" or "paused", source and manage_on: the store }.
Eligible: plan "family"; manage_on is the store, or null for a finite grant.
service: running | paused: whether the children's devices are protected (#2024). A failed payment alone does not pause.
pauses_at: the announced start of a pause, once every parent was warned. resumed_at: the end of the last pause.
```

Only `active` and `grace` give the plan. `pending` (first payment not cleared), `on_hold` (renewal failed and
store grace is over) and `paused` give none until the store takes a payment, and nothing is unpaired (Karim,
23 December 2026). A purchase is acknowledged to the store only when the store reports it on now and its own
stored row gives the family the plan; the verify route answers that stored state, `expired` for a purchase
whose expiry is past or missing. A `refunded`
purchase never grants again: `refunded_purchases` keeps the store and the reference hash, with no family, so
a refund that arrives before the purchase is bound still counts. `superseded` is a purchase replaced by a
plan change. `replaced_purchases` keeps that per family, apart from the purchase row, so a replaced purchase
never grants again even if it expires in between or is first seen after its replacement, and even if the
replacement is first seen when it has already ended. A replacement that was never paid replaces nothing. `abandoned` is a first payment that never cleared. A second paid purchase that overlaps the
first is kept and logged as `billing.duplicate_family_plan`, nothing more.

```
POST /v1/billing/apple/verify         (owner JWT, verified email)  { signedTransaction }
  → 200 { state, source: "app_store", productId, expiresAt, autoRenews } | 400 | 403 | 503
POST /v1/billing/apple/notifications  (App Store Server Notifications V2)  { signedPayload }
  → 204 applied, repeated or not ours | 400 malformed | 401 not signed by Apple for this app | 503 send again
```

Play access (#685) uses no Google key: the API signs a `GetCallerIdentity` request with its AWS task role, Google
checks it with AWS and lets that one role act as one service account, for one hour, for the Play Developer API
only. A missing setting or a refusal at any step answers 503 and changes no plan.

Every Google renewal has its own order under one purchase token, and a refund notice names the order. The row's
period is Play's latest successful order. A refund of that order ends the plan and is remembered for that order, so a
later paid month gives the plan again. For an earlier order the refund is only remembered and Play's current state is
applied. If Play cannot be asked the plan stays on, the answer is 503 so Google sends the notice
again, and `unanswered_refunds` keeps the SHA-256 of the purchase and of the order, the refund's time, the first try and the number of
tries. The hourly re-check asks Play again with doubling gaps, from an hour to a day, inside its 100 an hour. The record
goes only when the answer is applied. After 24 hours one line an hour, `billing.refund_unanswered`, gives the count and
rings an alarm, also while the re-check is switched off. When no order can be compared,
the refund ends the plan. Play names no period start, so between two orders the newer message wins.

App Store messages (#621) prove themselves by Apple's signature, checked with Apple's own library against a
pinned Apple root, the bundle id and the app id; this needs no Apple credential and no call to
Apple. Certificate revocation is not checked online. A purchase binds to a family only by `appAccountToken`,
which is `store_account_id` written as a UUID. Billing retry after store grace is `on_hold`. Apple keeps one
purchase id for life, so a refund is remembered per paid period: refunding an earlier month leaves a later paid
month alone, buying again after a refund works, and `REFUND_REVERSED` undoes the refund of its own period only.
The row names its paid period (`period_ref`, `period_started_at`) apart from `expires_at`, which grace moves past
the paid end. A message about an earlier period changes nothing; about the same period the store's newest message
wins, whatever order they arrive in. While a refund holds the plan off, `held_coverage` keeps what the store last said
about the period apart from the refund, so a reversal gives back that, or its own state if it is newer. A row without a period learns it from its next message. An expired
transaction sent by the app never ends a purchase already followed; only Apple's notices do. Sandbox purchases
are refused unless `APPLE_IAP_ALLOW_SANDBOX=true`, which App Review needs, and never share a row with real ones.

`active` is eligible only before expiry. `grace` remains eligible while the store keeps
that state, including after expiry, but only until `expires_at + 67 days`: the stores' documented
60-day recovery limit plus 7 days for a late push. Past that lost-push ceiling the row is ineligible
and one structured warning carries family id, source and hashed reference, never the raw token. The
warning is emitted per `entitlement()` read past the ceiling, so the metric counts reads, not unique rows;
a metric counts the rows the re-check below could not resolve. `expired` ends eligibility at the earlier of store expiry and the
effective verification time; `revoked` and `refunded` end at their effective time. Once `ended_at` exists
it only ever moves earlier. Among eligible rows,
latest expiry wins, then latest verification. A null expiry is ineligible and logged without a store
reference: there is no lifetime plan. When eligibility ends,
`requirePlan` and the agent rule projection wait until the next family-local 10:00 before refusing
premium enforcement; the response still reports the store's expiry. A premium route answers exactly
`402 { error: "plan_required" }`.

**Asking the store again (#815).** With `PLAY_RECHECK_ENABLED=true` the server asks Google, and with
`APPLE_RECHECK_ENABLED=true` and a key it asks Apple, about a purchase that
should have renewed, recovered or ended and was not heard of: first after 1 hour, then with doubling gaps up to a
day, at most 100 purchases an hour. It stops 100 days after the paid time or the store's last news, whichever is
later, and news starts the gaps again at 1 hour; an answer that repeats what is known is not news. A refund during
a paid period whose notice was lost is not found this way, because no check is due before the paid time passes. It also asks about a purchase another family's purchase replaced.
The answer goes through the same rules as a notice, dated from before the question, so a newer notice wins. No
answer, a refusal, "not found" or a reference that does not open changes nothing and counts as unresolved. For
this, `store_ref_enc` keeps the reference encrypted beside its hash; it is never logged, returned or used to find a
row, and it is refused unless its hash equals the row's. Apple's answer counts only through the signed transaction
and renewal inside it, and only for the purchase asked about. One store being down does not hold up the other.

**Pausing protection after a failed payment (#2024).** Off unless `PLAN_PAUSE_ENABLED=true`, which production refuses for
now. A pause needs the store's word (`on_hold` or `paused`), no other valid plan, at least 48 hours since every parent
was warned by e-mail, and the store's confirmation at that moment. It begins at 10:00 in the family's time zone and ends
with the payment. A renewal date that passed without news never leads to one. More than 2% of paying families, or more
than 5 if that is higher, within 24 hours stops the job until the team runs `dist/ops/service-pause-cli.js --release`;
`--resume <familyId>` ends one wrong pause and `--status` lists them. The state and its version are in `service_pauses`.
The device's rules answer carries them as `service` (`running` or `paused`) and `serviceVersion`.

**The same pause when a plan ends (#2024).** Only the store's own word ends a plan (`expired`, `revoked`, `refunded`), never
a date on our clock, and never an admin grant. A plan that will not renew is announced at once and once more 48 hours
before, or once only when the end is less than about three days away. Protection stops at the next 10:00 of the family's
day after the end, and never less than 48 hours after the last warning. `service_pauses.reason` keeps why: when a failed
payment turns into an ended plan, the parents are warned anew. The e-mail says how to remove OSRA Kids without paying.

A **free trial** (#2484) has no store, so its own date ends it. The first warning comes 7 days before the end, the
last at least 48 hours before the pause. A purchase ends the trial and any announced pause. A payment that has not
cleared is asked about first, and without the store's answer nothing is paused. Trials are not counted in the safety
stop for many families at once, because they end every day by themselves.

During a pause that answer also has nothing switched on, for apps that do not know the field; the parents' own rules stay
as they are. At each check-in a paused device gets `unlock`, and `resume_internet` if its internet was paused, until a
release stands after its last lock. The internet command counts from the newest "pause internet" that was asked for, however long ago, also one that failed or ran out: its answer may only have got lost. One that ran out is sent again at once. After one that failed or was never answered, the wait starts at two minutes and doubles with each in a row, up to a day. `lock`, `pause`, `wind_down`, `pause_internet`, `locate_now` and `bonus_time` are
refused with 409 `service_paused` and expire if they were waiting. Messages, searches, videos, places, activity, app
lists, usage and alerts from the device are answered with success and dropped. **SOS never asks about the plan.** While an SOS is
open, the newest place its phone sends is put on that alert and kept nowhere else. Ringing,
check-in, battery, permission reports and removal with the parent PIN go on. Alerts about the protection itself are kept
hidden, except those that come only once, such as an uninstall, a replaced phone or a use of the parent PIN:
parents get them during a pause too. A silence that begins in a pause is told after it. A fault while reading the pause changes nothing on the device.

`PREMIUM_FEATURES` is the sole feature table and starts empty until maintainer decision M3. Agent rule
reads, rule-sync publication and parent-write fan-out omit listed fields when enforcement has lapsed;
the parent's stored rules and response remain intact. The local grant script requires a future expiry
no more than 366 days away and has no public route. Its AWS CLI and SQL boundaries are fake-tested; no agent makes an AWS call.
