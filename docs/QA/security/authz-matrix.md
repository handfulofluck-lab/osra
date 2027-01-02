# API authorization matrix (plan 2.7)

**Status:** the expected statuses are read from the guards at the cited lines. Coverage is in §1a. The refusal
columns are asserted live by probe section Q. §6 lists what is still a GAP after Q.

- **Author:** Ahmed (security + testing).
- **Read from:** `main@bbda837`. Every route line and every cited line in a route row was re-checked against `main@7b8e404`, after #331 merged.
- **Scope:** the API only (`services/api`). Device HMAC routes are in their own table, because their callers
  are signing keys, not JWTs.

## How to read a cell

The matrix has one row per route, as registered (prefix from `services/api/src/server.ts:93-114`, plus the
two realtime routes from `src/realtime/gateway.ts`). It has one column per caller.

| Code | Meaning | Where it comes from |
|---|---|---|
| `200` / `201` / `202` / `204` | allowed, with the route's success status | the handler |
| `403p:<perm>` | `403 permission_required`, **unless** the invite granted `<perm>`, then the success status | `requirePermission`, `middleware/requireFamily.ts:151-161` |
| `403p:<perm>` on a **read** in the Guardian column | since the ADR-0014 amendment (2026-10-26, #399/#401) a guardian needs `<perm>` for that read; owners and co-parents are unchanged | `requireGuardianRead`, `middleware/requireFamily.ts` |
| `403o` | `403 owner_role_required` | `requireOwner`, `requireFamily.ts:135-144` |
| `403r` | `403 parent_role_required` (a device token on a parent route) | `requireParent`, `requireFamily.ts:106-109` |
| `403f` | `403 forbidden`: the resource is in another family, or a device that isn't the caller | `requireFamily.ts:229-232`, `requireOwnDevice` `:253-262` |
| `403c` | `403 cross_child_forbidden`: a device token reading another child | `requireFamily.ts:233-239` |
| `403d` | `403 device_role_required` (a parent token on a device-only route) | `routes/devices.ts:207-212`, `:461`; `routes/location.ts:75-78` (`pingAuth`, since #331) |
| `401` | `401 unauthorized` | JWT verify failure, or `isBearerSession` false (`lib/sessions.ts`) |
| `401dr` | `401 device_revoked` | the global hook, `server.ts:70-87`, plus `devices.ts:647-657` |
| `401s` | `401 session_revoked`: a parent token after `logout-all`, a password reset, an MFA change, an invite move, or the refresh-reuse theft response | the global hook, `server.ts:84-86` (it runs before every route's own preHandlers); `isParentSessionLive`, `lib/sessions.ts:123-145` |
| `428` | consent gate: `428` while the child's consent is withdrawn or missing | `middleware/requireConsent.ts`, or `assertProcessingAllowed` inside the handler |
| `own` | the route reads only the caller's own family or parent, so there's no "other family" target to test | the handler's `where` clause |
| `—` | doesn't apply to this route |  |

### Callers (columns)

| Column | Who | How the token is minted |
|---|---|---|
| **Owner** | the parent who created the family (`Parent.role = owner`) | `/v1/auth/register` or `/login` |
| **Co-parent** | invited parent, `role = co-parent`, with the permissions on the invite | invite accept |
| **Guardian** | invited adult, `role = guardian`, with the permissions on the invite | invite accept |
| **Other fam.** | an owner of a **different** family, aiming at this family's resource id | `/register` |
| **Own dev.** | the paired device whose id or child the route names | `/v1/devices/pair/claim` |
| **Sib. dev.** | another paired device in the **same** family (a sibling's phone) | `/pair/claim` |
| **Revoked** | a device token whose device was unpaired (`DELETE /v1/devices/:id`) | — |
| **Revoked session** | a parent access token (any family role) after its session was revoked. Parent tokens live 7 days (`lib/sessions.ts:24`), so this column is what holds after a theft | `logout-all`, password reset, MFA enable, invite accept, refresh reuse |
| **Expired** | any JWT past `exp` | — |
| **Wrong purpose** | a signed JWT with a `purpose` claim: `password_reset`, `mfa_recovery`, `mfa_reset_confirm`, `mfa_reset_cancel` | `/reset/request`, `/mfa/recover`, `/mfa/reset/request` |
| **None** | no `Authorization` header | — |

The JWT `role` is `parent` for owner, co-parent and guardian (`lib/sessions.ts`, `signParentToken`). They
differ only by the `Parent` row's `role` and `permissions`, which `requireOwner` and `requirePermission`
read. So the co-parent and guardian columns show the same codes unless a route names a role.

## 1. JWT routes

### `/v1/alerts` (`routes/alerts.ts`)

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `GET /v1/alerts` | 58 | 200 | 200 | 403p:alerts | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/alerts/:id/ack` | 81 | 200 | 403p:alerts | 403p:alerts | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |

### `/v1/devices` (`routes/devices.ts`)

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `POST /v1/devices/register` | 234 | 201 | 403p:devices | 403p:devices | 403f (child check, `:242`) | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 (`:245`) |
| `POST /v1/devices/pair` | 262 | 201 | 403p:devices | 403p:devices | 403f (`:270`) | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 (`:273`) |
| `POST /v1/devices/pair/claim` | 311 | — | — | — | — | — | — | — | — | — | — | 202 pending claim with a live code (no token), 409 if the code already has one, else 404 | 428 (`:329`) |
| `GET /v1/devices/pair/:code/claim` | 339 | 200 | 403p:devices | 403p:devices | 404 (family check, `:344`) | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/devices/pair/claims/:claimId/approve`, `/deny` | 361 | 200 (409 once decided) | 403p:devices | 403p:devices | 404 (family check, `:365`) | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/devices/pair/claims/:claimId/poll` | 398 | — | — | — | — | — | — | — | — | — | — | the poll secret is the credential: 202 pending, 201 token once after Allow, 410 denied, else 404 (ten wrong secrets burn the claim) | 428 (`:417`) |
| `GET /v1/devices` | 332 | 200 | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/devices/:id` | 345 | 200 | 200 | 200 | 403f | 200 | 403f (`:348`) | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/devices/:id/apps` | 368 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/devices/:id/apps` | 398 | 403d (F2) | 403d (F2) | 403d (F2) | 403f | 202 | 403f | 401dr | 401s | 401 | 401 | 401 | 428 (`:403`) |
| `POST /v1/devices/:id/command` | 422 | 200 | 403p:devices | 403p:devices | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 except safe-direction commands (`:432`) |
| `GET /v1/devices/:id/commands` | 458 | 403d | 403d | 403d | 403f | 200 | 403f (`:462`) | 401dr | 401s | 401 | 401 | 401 | 428 (`:465`) |
| `POST /v1/devices/:id/commands/:commandId/ack` | 471 | 403f (`:474`) | 403f | 403f | 403f | 200, or 404 `no_delivered_command` | 403f | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/devices/:id/commands/history` | 483 | 200 | 200 | 200 | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/devices/:id/commands/:commandId` | #1108 | 200, status and times only; 404 for another device's command | 200 | 200 | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/devices/:id/reset-pin` | child reset, #1108 | 202 after password (and code); 401 `reauth_failed` | 403p:devices | 403p:devices | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `POST /v1/devices/:id/push-token` | 512 | 403d | 403d | 403d | 403f | 204 | 403f | 401dr | 401s | 401 | 401 | 401 | none, by decision (`:507`) |
| `POST /v1/devices/:id/telemetry` | 531 | 403d (F2) | 403d (F2) | 403d (F2) | 403f | 202 | 403f | 401dr | 401s | 401 | 401 | 401 | 428 (`:537`) |
| `POST /v1/devices/:id/activity` | 577 | 403d (F2) | 403d (F2) | 403d (F2) | 403f | 202 | 403f | 401dr | 401s | 401 | 401 | 401 | 428 (`:583`) |
| `DELETE /v1/devices/:id` | 632 | 200 | 403p:devices | 403p:devices | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |

### `/v1/family` (`routes/family.ts`, `routes/invites.ts`)

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `GET /v1/family/me` | family 48 | 200 | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `PATCH /v1/family/me` | family 108 | 200 | 403o | 403o | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/family/children` | family 120 | 201 with inline consent, else 428 | 403o | 403o | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 (`:135`, `:164`) |
| `GET /v1/family/children/:id` | family 168 | 200 | 200 | 200 | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `PATCH /v1/family/children/:id` | family 179 | 200 | 403p:rules (F3) | 403p:rules (F3) | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `DELETE /v1/family/children/:id` | family 193 | 200 | 403o | 403o | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/family/children/:id/consent` | family 199 | 201 | 403o | 403o | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/family/children/:id/consent` | family 236 | 200 | 200 | 200 | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/family/children/:id/consent/revoke` | family 270 | 200 | 403o | 403o | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/family/deletion` (#2400) | family | 200 | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/family/deletion/cancel` (#2400; `403 owner_only` for the others after one of them cancelled the last request) | family | 200 | 200 | 200 | 409 | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/family/export` | family 300 | 200 | 403o | 403o | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/family/invites` | invites 33 | 201 | 403o | 403o | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/family/invites` | invites 61 | 200 | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/family/invites/:id/accept` | invites 71 | 200 if the token's email matches, else 403 `email_mismatch` | same | same | same | 401 (no Parent row, `:81`) | 401 | 401dr | 401s | 401 | 401 | 401 | — |
| `DELETE /v1/family/invites/:id` | invites 115 | 200 | 403o | 403o | 403f (`:120`) | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `DELETE /v1/family` (#442: re-auth body, `401 reauth_failed`) | family 349 | 200 | 403 `owner_role_required` | 403 `owner_role_required` | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |

On the owner-only routes, the "Other fam." caller is an owner, so `requireOwner` passes and `requireFamily`
answers `403f`. A co-parent or guardian of another family would get `403o` first.

### `/v1/location` (`routes/location.ts`)

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `POST /v1/location/ping` | 187 | 403d (F4) | 403d (F4) | 403d (F4) | 403d (F4) | 201 | 403c / 403 `device_mismatch` when the body names another child or device (`:243-247`) | 401dr (`:81-84`) | 401s | 401 | 401 | 401, unless the request is HMAC-signed (§2) | 428 (`:259`) |
| `GET /v1/location/:childId/latest` | 330 | 200 | 200 | 403p:location | 403f | 200 | 403c | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/location/:childId/history` | 341 | 200 | 200 | 403p:location | 403f | 200 | 403c | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/location/geofences/:childId` | 365 | 200 | 200 | 403p:location | 403f | 200 | 403c | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/location/geofences` | 372 | 201 | 403p:location | 403p:location | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `DELETE /v1/location/geofences/:id` | 381 | 200 | 403p:location | 403p:location | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |

"Sib. dev." here means a device of a **different child** in the same family. Two devices of the same child
are both "own child" on the child-scoped reads.

### `/v1/rules` and `/v1/controls` (`routes/rules.ts`, `routes/controls.ts`)

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `GET /v1/rules/:childId` | rules 145 | 200 | 200 | 200 | 403f | 200 | 403c | 401dr | 401s | 401 | 401 | 401 | 428 for a device only (`:150`) |
| `PUT /v1/rules/:childId` | rules 156 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `PATCH /v1/rules/:childId` | rules 174 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `POST /v1/controls/children/:childId/pause-internet` | controls 42 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `POST /v1/controls/children/:childId/pause` | controls 48 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `POST /v1/controls/children/:childId/resume-internet` | controls 61 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | exempt (safe direction) |
| `POST /v1/controls/children/:childId/resume` | controls 66 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | exempt (safe direction) |
| `POST /v1/controls/children/:childId/bonus` | controls 73 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `POST /v1/controls/children/:childId/wind-down` | controls 97 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | 428 |
| `GET /v1/controls/children/:childId/status` | controls 111 | 200 | 403p:rules | 403p:rules | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |

### Reports and content reads (`routes/reports.ts`, `routes/social.ts`, `routes/content.ts`)

Every route here is `[requireParent, requireFamily(child)]`, with `childId` taken from the query string,
except `wellbeing`, which takes it from the path. None names a permission or the consent gate.

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `GET /v1/reports/activity?childId=` | reports 40 | 200 | 200 | 403p:social | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/reports/summary?childId=` | reports 59 | 200 | 200 | 200 | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/reports/usage?childId=` | reports 70 | 200 | 200 | 200 | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/reports/web?childId=` | reports 83 | 200 | 200 | 403p:social | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/reports/wellbeing/:childId` | reports 92 | 200 | 200 | 200 | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/social/events?childId=` | social 166 | 200 | 200 | 403p:social | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/content/searches?childId=` | content 264 | 200 | 200 | 403p:social | 403f | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |

A missing `childId` is `400 missing_childId` from `requireFamily` (`requireFamily.ts:220-223`), before any data is read.

### Parent-only, per-parent (`routes/digests.ts`, `routes/me.ts`)

These read or write only rows keyed by the caller's own id or family, so there's no other-family target.
The digest row is keyed by **family**, not by parent, so since #354 writing it and sending it are owner actions (`403o` for a co-parent or guardian).

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `GET /v1/digests/prefs` | digests 159 | 200 | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `PUT /v1/digests/prefs` | digests 177 | 200 | 403o | 403o | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/digests/send-now` | digests 271 | 200 | 403o | 403o | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `POST /v1/me/push-token` | me 21 | 201 | 201 | 201 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `DELETE /v1/me/push-token` | me 35 | 200 | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/me/push-tokens` | me 43 | 200 | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |
| `DELETE /v1/me` (#442: re-auth body, `401 reauth_failed`) | me 65 | 409 `owner_must_delete_family` | 200 | 200 | own | 403r | 403r | 401dr | 401s | 401 | 401 | 401 | — |

### Any bearer: parent or device (`routes/blocklists.ts`, `routes/insights.ts`)

`requireAuth` is role-agnostic on purpose (`requireFamily.ts:90-92`): agents read these too.

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `GET /v1/blocklists` | blocklists 12 | 200 | 200 | 200 | 200 | 200 | 200 | 401dr | 401s | 401 | 401 | 401 | — |
| `GET /v1/insights/apps?packageId=` | insights 33 | 200 / 404 | 200 / 404 | 200 / 404 | 200 / 404 | 200 / 404 | 200 / 404 | 401dr | 401s | 401 | 401 | 401 | — |

### Realtime (`src/realtime/gateway.ts`)

| Route | Line | Owner | Co-parent | Guardian | Other fam. | Own dev. | Sib. dev. | Revoked | Revoked session | Expired | Wrong purpose | None | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `POST /v1/ws-ticket` | 23 | 200 | 200 | 200 | own | 403r (`:41-42`) | 403r | 401dr (`:35-39`) | 401s (F5: in-route too) | 401 | 401 (Q4) | 401 | — |
| `GET /v1/ws?ticket=` | 53 | upgrade with a live ticket; the socket is bound to the ticket's family | same | same | a ticket is single-use and maps to one family | — | — | — | — | — | — | `401 ticket_required` without a ticket, or with `?token=` (`:61-68`) | — |

### Public (`routes/health.ts`)

| Route | Line | Every caller |
|---|---|---|
| `GET /health` | 9 | 200 |
| `GET /health/deep` | 14 | 200 while the DB and Redis are up |
| `GET /v1/digests/confirm` | digests 203 | 200 page for a well-formed token, and nothing is spent; 400 for a malformed one |
| `POST /v1/digests/confirm` | digests 239 | 200 for a live token, which spends it; 404 for an unknown, expired or used one; 400 for a malformed one. A form POST gets the HTML page, a JSON caller gets JSON |
| `GET /v1/account/delete` (#442 PR 3) | account 280 | 200 page (the in-app steps and the email form) |
| `POST /v1/account/deletion-request` (#442 PR 3) | account 288 | 202 with one body for every well-formed address, known or not, answered before the lookup; 400 for a malformed one. `AUTH_RATE_LIMIT` |
| `GET /v1/account/delete/confirm?token=` (#442 PR 3) | account 305 | 200 password page for a live token, and nothing is spent; 404 page for an unknown, expired or used one; 400 page for a malformed one |
| `POST /v1/account/delete/confirm` (#442 PR 3) | account 323 | 200 for a live token **and** the right password (and MFA code): spends it and erases (owner: the family; anyone else: themselves); 401 page on a wrong password or code, the token not spent; 404/400 page for a dead or malformed token. With two steps and no authenticator (#2379): the password sends a code to the sign-in phone and deletes nothing; then `step=code` with that code, or `step=recovery` with the password and one unused recovery code. 409 page for no phone or one verified less than 24 hours ago; 429 page for too many wrong codes or a second code within a minute; 503 page if the message could not be sent. `AUTH_RATE_LIMIT` |
| `GET /v1/account/delete/cancel?token=` (#2400) | account | 200 one-button page for a token of that purpose while the wait runs, and nothing changes; 409 page once the deletion has started or is done; 404 page for any other token |
| `POST /v1/account/delete/cancel` (#2400) | account | Cancels the request the token names: 200 page, also the second time; 409 and 404 pages as above |
| `GET /reset?token=` (#789) | linkPages | 200 new-password form for a token this API signed for `password_reset`, and nothing is spent; 404 page otherwise |
| `POST /reset` (#789) | linkPages | Calls `POST /v1/auth/reset/confirm` in-process with the caller's address: 200 page once; 404 page for a spent, superseded or expired link; 400 page (link not spent) for a short password or two different ones; 503 page with the link still usable. The inner route's `AUTH_RATE_LIMIT` applies |
| `GET /mfa/reset/confirm?token=`, `GET /mfa/reset/cancel?token=` (#789) | linkPages | 200 one-button page for a token of that purpose, and nothing changes; 404 page otherwise |
| `POST /mfa/reset/confirm`, `POST /mfa/reset/cancel` (#789) | linkPages | Call the `/v1/auth/mfa/reset/...` route of the same name in-process: its outcome as a page. Cancel reports "cancelled" only for a cancelled state. The inner route's `AUTH_RATE_LIMIT` applies |
| `GET /invite/accept?token=` (#789) | linkPages | The token is the mail's own secret (64 hex), not `invite.id`. 200 password form for a live invitation, byte-identical whether or not the invited address has an account or MFA; reads no account and changes nothing; 404 page for an unknown, used, revoked or malformed link, and for an invite id |
| `POST /invite/accept` (#789) | linkPages | 200 for a live invitation **and** the invited account's password (and MFA code): moves the account, ends its sessions, spends the invitation; 401 with one identical page for every refusal (no account, wrong password, wrong or missing code, no authenticator bound), nothing changed; 404 page for a dead link. `AUTH_RATE_LIMIT` |
| `GET /dashboard` (#789) | linkPages | 200 page ("open the app"); reads nothing |

The two confirmation routes (#354) take no session: the token in the mailed link is the credential, and
the answers say nothing about which addresses are on a list. Covered by t:digests-abuse.test.ts:497 (GET
spends nothing), :306 (the browser's form POST), :341 (expired and never issued), :531 (a spent link is
404), and by p:R1–R6, which send the requests a browser sends against a live server.

The four account-deletion routes (#442 PR 3, the Play web link) take no session either, and the mailed
token is **not** enough on its own: the confirm POST needs the password, and the MFA code when MFA is on,
through the same `checkReauth` as `DELETE /v1/family` and `DELETE /v1/me`. Covered by
t:account-deletion-web.test.ts W1–W2 (known and unknown addresses answer alike, before the lookup), W4 (hash
only at rest), W5 (a newer link kills the older), W8 (GET spends nothing; `no-store`, `no-referrer`, no
account secret on the page), W9–W10 (expired, used, unknown, malformed), W11–W12 (owner erases the family,
a co-parent only themselves), W13–W14 (wrong password or code: nothing erased, token kept), W15–W16 (single
use, also under two racing submits), W18 (`AUTH_RATE_LIMIT` on both POSTs), W19 (no token in the request
log). GAP: the probe rows (the same answer and timing for unknown and known emails against a live server),
Ahmed's per the #442 design.

## 1a. Coverage of the §1 cells

How to read it: `t:<file>:<line>` is the `it(` line of a unit test in `services/api/test/`, and `p:<id>` is a
check in `services/api/scripts/qa-probe.mjs`. A cell is listed only when a test or probe check **asserts
that status for that caller on that route**. Everything else in the row is **GAP**. Lines are as at
`main@7b8e404`.

**One structural fact decides the last five columns.** The unit-test harness (`test/helpers.ts:115-125`,
`buildApp`) registers the routes without the global `preHandler` in `server.ts:70-87`. That hook is the
**only** place a revoked device is refused on most routes, and the only `sv` session check in front of
the `requireAuth` routes (`requireAuth` checks the `jti`, not the session version,
`middleware/requireFamily.ts:59-88`). So no unit test can cover a revoked-device or revoked-session cell
whose route relies on the hook. Only the probe, against a live server, can.

### The shared columns: revoked device, revoked session, expired, wrong purpose, no token

| Column | Guard | Asserted today on | Everything else |
|---|---|---|---|
| Revoked (device) | global hook `server.ts:77-82`; also `devices.ts:647-657`, `location.ts:79-86`, `gateway.ts:35-40` | `GET /v1/devices/:id` (p:G9; t:token-hygiene.test.ts:188), `GET /v1/rules/:childId` (p:G10), `POST /v1/location/ping` (p:G11, p:M5), `POST /v1/ws-ticket` (p:G12), `GET /v1/devices/:id/commands` (p:M5) | **GAP** on the other 46 JWT routes |
| Revoked session | global hook `server.ts:84-86`; also `requireParent`, `requireFamily`, `requireJwt` | `GET /v1/family/me` (p:N2, p:N3), `POST /v1/auth/logout-all` (t:sessions-and-roles.test.ts:63, :80, :104, :130, :146), `GET /v1/rules/:childId` (t:sessions-and-roles.test.ts:284) | **GAP** on the rest, including the three `requireAuth` routes, where the hook was the only `sv` check until F5 |
| Expired | `@fastify/jwt` verify → 401 in every guard | none. The nearest is p:A6, a garbage JWT on `GET /v1/family/me` (signature failure, same 401 branch) | **GAP** on every route |
| Wrong purpose | `isBearerSession` in each guard (`lib/sessions.ts:79-81`) | `POST /v1/location/ping` (p:G18; t:location-auth.test.ts:29), `GET /v1/rules/:childId` (t:sessions-and-roles.test.ts:164), `GET /v1/family/me` (p:O7), `POST /v1/ws-ticket` (t:realtime.test.ts:135) | **GAP** on the rest. The auth routes are in §3 |
| None | each guard's verify → 401 | `GET /v1/alerts` (t:alerts.test.ts:462), `GET /v1/devices` (t:devices.test.ts:258), `GET /v1/family/children/:id` (t:family.test.ts:162), `GET /v1/family/me` (t:family.test.ts:223), `GET /v1/rules/:childId` and `PUT` (t:rules.test.ts:267), the three controls in t:controls.test.ts:291, `GET /v1/reports/summary` (t:reports.test.ts:120), `GET /v1/reports/activity` (t:social.test.ts:357), `GET /v1/social/events` (t:social.test.ts:249), `GET /v1/digests/prefs` (t:reports.test.ts:339), `POST /v1/digests/send-now` (t:reports.test.ts:376), `POST /v1/me/push-token`, `DELETE` (t:email.test.ts:326), `GET /v1/blocklists` (t:blocklists.test.ts:38), `GET /v1/insights/apps` (t:review-fixes.test.ts:101), `GET /v1/devices/:id/apps` (t:device-apps.test.ts:246), `GET /v1/ws` (t:realtime.test.ts:147) | **GAP** on the rest |

**Closed by probe section Q** (`services/api/scripts/qa-probe.mjs`, "Q. plan 2.7 authorization matrix").
Each check walks one column across all 65 JWT routes of §1, and names every route whose answer is wrong:

| Check | Column | Caller | Expected on every route |
|---|---|---|---|
| p:Q1 | Revoked (device) | `d1`, unpaired at G8 | `401 device_revoked` |
| p:Q2 | Revoked session | owner A's token from before N2's `logout-all` | `401 session_revoked` |
| p:Q3 | Expired | owner A's claims, `exp` a minute ago (needs `JWT_SECRET`) | `401` |
| p:Q4 | Wrong purpose | a `password_reset` token for owner A (needs `JWT_SECRET`) | `401` |
| p:Q5 | None | no `Authorization` header | `401` |

So every cell in these five columns is now covered, live, by one check per column. Without `JWT_SECRET` in
the probe environment, Q3 and Q4 report `target`, the way G18 does.

### Per-route cells: owner, co-parent, guardian, other family, own device, sibling device, consent

`Co`/`Gu` count as covered when the refusal (`403p`/`403o`) is asserted for that role. The "with the
permission → 2xx" half is listed separately where a test has it.

- **`GET /v1/alerts`**: Ow t:alerts.test.ts:27 · Own dev. and sibling `403r` t:alerts.test.ts:462 · Co p:Q6d · Gu `403p:alerts` p:Q6e, t:guardian-reads.test.ts · no GAP in these columns.
- **`POST /v1/alerts/:id/ack`**: Ow t:alerts.test.ts:84 · Co with and without `alerts` t:sessions-and-roles.test.ts:351, p:N7 · OF t:alerts.test.ts:474 · Gu p:Q6 · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/devices/register`**: Ow t:devices.test.ts:120 · Co without `devices` t:devices.test.ts:143, p:N6b · OF t:devices.test.ts:221, p:B8 · Own dev. `403r` t:devices.test.ts:245 · Consent t:consent.test.ts:434 · GAP: Gu.
- **`POST /v1/devices/pair`**: Ow t:pairing.test.ts:65 · Co t:pairing.test.ts:95, p:N6c · OF t:pairing.test.ts:123 · Own dev. t:pairing.test.ts:145 · Consent t:consent.test.ts:417 · GAP: Gu.
- **`POST /v1/devices/pair/claim`** (plan 2.7, the parent approves each new device): pending claim, no token t:pairing.test.ts, p:G2b · second claim 409 t:pairing.test.ts, p:G2c · unknown or expired 404 t:pairing.test.ts · device text cleaned t:pairing.test.ts · GAP: the consent 428 at claim time.
- **`GET /v1/devices/pair/:code/claim`**, **`POST /v1/devices/pair/claims/:claimId/approve`**, **`/deny`**: Ow t:pairing.test.ts · Co without `devices` t:pairing.test.ts · OF 404 t:pairing.test.ts, p:G2e (all three) · Deny 410 and the code burned p:G2f, p:G2g · Revoked session, Expired, Wrong purpose, None p:Q2–Q5 · Gu, Co p:Q6 · devices p:Q7 · audit row t:pairing.test.ts.
- **`POST /v1/devices/pair/claims/:claimId/poll`**: token once after Allow t:pairing.test.ts · wrong secret 404 t:pairing.test.ts, p:G2d · nine wrong secrets leave it p:G2h, ten burn it t:pairing.test.ts, p:G2i · consent withdrawn 428 t:pairing.test.ts.
- **`GET /v1/devices`**: Ow t:devices.test.ts:258 · Own dev. p:G3 · Co, Gu p:Q6c, p:Q6d · no GAP in these columns.
- **`GET /v1/devices/:id`**: Ow t:devices.test.ts:276 · Sibling `403f` p:G4, p:G5 (no secret leaked) · Co, Gu p:Q6c, p:Q6d · GAP: Own dev., OF.
- **`GET /v1/devices/:id/apps`**: Ow t:device-apps.test.ts:206 · Co without and with `rules` t:device-apps.test.ts:263, p:N6f · OF t:device-apps.test.ts:246, p:G26 · devices `403r` t:device-apps.test.ts:246 · GAP: Gu.
- **`POST /v1/devices/:id/apps`**: Ow and Gu `403d` t:device-apps.test.ts:164 · Own dev. t:device-apps.test.ts:32, p:G24 · Sibling t:device-apps.test.ts:137, p:G27 · OF t:device-apps.test.ts:137 · Consent t:device-apps.test.ts:184, p:J3e · GAP: Co.
- **`POST /v1/devices/:id/command`**: Ow t:devices.test.ts:22 · Co without `devices` p:N6 · OF t:devices.test.ts:69, p:B3 · Consent t:consent.test.ts:239, p:J3c · Gu p:Q6 · devices `403r` p:Q7 · no GAP in these columns.
- **`GET /v1/devices/:id/commands`**: Own dev. t:devices.test.ts:45, p:K1 · Ow `403d` t:devices.test.ts:45, p:B11 · Consent t:consent.test.ts:211, p:J3b · GAP: Co, Gu, OF, sibling.
- **`POST /v1/devices/:id/commands/:commandId/ack`**: Own dev. t:mfa-reset.test.ts:977, p:K3 · GAP: parents, OF, sibling. The e2e has "parent cannot ack a device command (403)" (`e2e.mjs`), but e2e isn't one of the coverage sources here.
- **`GET /v1/devices/:id/commands/history`**: Ow t:devices.test.ts:816, p:B11b · Co, Gu p:Q6c, p:Q6d · OF p:Q8 · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/devices/:id/push-token`**: Own dev. t:devices.test.ts:311, p:P1 · Sibling t:devices.test.ts:333, p:P2 · Ow and Co `403d` t:devices.test.ts:356, p:P3, p:N6d · GAP: Gu, OF.
- **`POST /v1/devices/:id/telemetry`**: Ow `403d` t:devices.test.ts:607 · Own dev. t:devices.test.ts:542, p:G21 · Sibling t:devices.test.ts:607, p:G20 · OF t:devices.test.ts:590 · GAP: Co, Gu, Consent (p:J3b covers ping, rules and commands, not telemetry).
- **`POST /v1/devices/:id/activity`**: Ow `403d` t:devices.test.ts:652 · Own dev. t:devices.test.ts:703 · Sibling t:devices.test.ts:652 · OF t:social.test.ts:311 · GAP: Co, Gu, Consent.
- **`DELETE /v1/devices/:id`**: Ow t:devices.test.ts:768 · Own dev. `403r` t:devices.test.ts:768 · GAP: Co, Gu, OF.
- **`GET /v1/family/me`**: Ow t:family.test.ts:92 · Own dev. t:family.test.ts:223, p:G6 · Co, Gu p:Q6c, p:Q6d · Gu without `location` gets no `geofences` p:Q6e, t:guardian-reads.test.ts · no GAP in these columns.
- **`PATCH /v1/family/me`**: Ow t:timezone.test.ts:104 · Co, Gu `403o` p:Q6, p:Q6b · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/family/children`**: Ow t:family.test.ts:57 · Co `403o` t:sessions-and-roles.test.ts:362 · Own dev. t:pairing.test.ts:341 · Consent t:family.test.ts:23, :40, :76, p:C1 · GAP: Gu.
- **`GET /v1/family/children/:id`**: Ow t:family.test.ts:127 · OF t:family.test.ts:149, p:B1 · Co, Gu p:Q6c, p:Q6d · devices `403r` p:Q7 · no GAP in these columns.
- **`PATCH /v1/family/children/:id`**: Ow t:family.test.ts:280 · Gu without and with `rules` t:sessions-and-roles.test.ts:332 · Consent t:consent.test.ts:399 · Co p:Q6b · devices `403r` p:Q7 · GAP: OF.
- **`DELETE /v1/family/children/:id`**: Ow t:family.test.ts:169, p:M4 · Co `403o` t:sessions-and-roles.test.ts:362, p:N6 · OF p:M3 · Gu p:Q6 · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/family/children/:id/consent`**: Ow t:family.test.ts:332 · Co, Gu `403o` p:Q6, p:Q6b · devices `403r` p:Q7 · GAP: OF.
- **`GET /v1/family/children/:id/consent`**: Ow t:consent.test.ts:80 · Co, Gu p:Q6c, p:Q6d · OF p:Q8 · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/family/children/:id/consent/revoke`**: Ow t:consent.test.ts:40 · Co t:sessions-and-roles.test.ts:362 · OF t:consent.test.ts:65 · Gu p:Q6 · devices `403r` p:Q7 · no GAP in these columns.
- **`GET /v1/family/export`**: Ow t:family.test.ts:392 · Co, Gu `403o` p:Q6, p:Q6b, t:guardian-reads.test.ts (owner-only since #326) · devices `403r` p:Q7 · no GAP in these columns.
- **`DELETE /v1/family`**, **`DELETE /v1/me`** (#442): Ow, Co, Gu t:account-deletion.test.ts D1–D5, M1–M3 · revoked session after the deletion t:account-deletion.test.ts T1–T3 · GAP: devices `403r`, Other fam., and the probe. Both routes are **not** in qa-probe's 65-route walk yet: a walk with a live owner token would delete the probe family, so Ahmed's rows use a throwaway family (#442 design, probe rows).
- **`POST /v1/family/invites`**: Ow t:invites.test.ts:52, p:N4 · non-owner t:invites.test.ts:88 · Gu (as a role) p:Q6 · devices `403r` p:Q7 · no GAP in these columns.
- **`GET /v1/family/invites`**: Ow t:invites.test.ts:125 · Co, Gu p:Q6c, p:Q6d · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/family/invites/:id/accept`**: match t:invites.test.ts:139, p:N5 · mismatch t:invites.test.ts:226 · unknown t:invites.test.ts:243 · GAP: a device token (401).
- **`DELETE /v1/family/invites/:id`**: Ow, non-owner, other family t:invites.test.ts:270 · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/location/ping`**: every parent role `403d` t:location-auth.test.ts:64, :81, p:G15, p:G17 · Own dev. t:location-auth.test.ts:119, p:G7b, p:G7c · Sibling t:location-auth.test.ts:135, p:G16 · device of another family t:location-auth.test.ts:103 · Consent t:consent.test.ts:179, t:location-events.test.ts:93, p:J3b · no GAP in these columns.
- **`GET /v1/location/:childId/latest`**: Ow t:geofence.test.ts:606 · OF t:geofence.test.ts:632 · Own dev. t:location-auth.test.ts:156 · Sibling t:location-auth.test.ts:170 · Co p:Q6d · Gu `403p:location` p:Q6e, t:guardian-reads.test.ts · no GAP in these columns.
- **`GET /v1/location/:childId/history`**: Ow t:geofence.test.ts:646 · Own dev. and sibling t:location-auth.test.ts:186, p:G13, p:G14 · Co p:Q6d · Gu `403p:location` p:Q6e, t:guardian-reads.test.ts · GAP: OF.
- **`GET /v1/location/geofences/:childId`**: Ow t:geofence.test.ts:709 · Own dev. and sibling t:location-auth.test.ts:211 · Co p:Q6d · Gu `403p:location` p:Q6e, t:guardian-reads.test.ts · GAP: OF.
- **`POST /v1/location/geofences`**: Ow t:geofence.test.ts:721 · OF t:geofence.test.ts:816, p:B4 · Consent t:consent.test.ts:468 · Co, Gu `403p:location` p:Q6, p:Q6b · devices `403r` p:Q7 · no GAP in these columns.
- **`DELETE /v1/location/geofences/:id`**: Ow and OF t:geofence.test.ts:838 · Own dev. `403r` t:geofence.test.ts:861 · GAP: Co, Gu.
- **`GET /v1/rules/:childId`**: Ow t:rules.test.ts:223 · Gu reads t:sessions-and-roles.test.ts:315 · OF t:rules.test.ts:187 · Own dev. t:rules.test.ts:459, p:G13 · Sibling t:rules.test.ts:473, p:G14 · Consent for the device only t:consent.test.ts:197, p:J3b · Co, Gu p:Q6c, p:Q6d · no GAP in these columns.
- **`PUT /v1/rules/:childId`**: Ow t:rules.test.ts:74 · OF p:B2 · Own dev. t:pairing.test.ts:355 · Consent t:consent.test.ts:289, :324, :358, p:J3 · GAP: Co, Gu.
- **`PATCH /v1/rules/:childId`**: Ow t:rules.test.ts:283 · Gu without `rules` t:sessions-and-roles.test.ts:315 · Co without `rules` p:N6 · devices `403r` p:Q7 · GAP: OF, Consent.
- **`POST /v1/controls/children/:childId/pause-internet`**, **`/pause`**, **`/resume-internet`**, **`/resume`**, **`/bonus`**, **`/wind-down`**, **`GET …/status`**:
  - Ow: t:controls.test.ts:89, :122, :152, :212 (pause-internet, resume-internet, bonus, wind-down, status).
  - OF on every route: t:controls.test.ts:271.
  - Consent: t:consent.test.ts:452 (pause), :224 (resume stays open), p:J3, p:J3c.
  - Co, Gu `403p:rules` on all seven p:Q6, p:Q6b · devices `403r` on all seven p:Q7 · GAP: Ow on `/pause` and `/resume` (aliases).
- **`GET /v1/reports/activity`**: Ow t:social.test.ts:325 · OF t:social.test.ts:357 · Co p:Q6d · Gu `403p:social` p:Q6e, t:guardian-reads.test.ts · devices `403r` p:Q7 · no GAP in these columns.
- **`GET /v1/reports/summary`**: Ow t:reports.test.ts:71 · OF t:reports.test.ts:120 · devices t:reports.test.ts:138 · Co, Gu p:Q6c, p:Q6d · Gu without `social` gets no `topBlockedDomains` p:Q6e, t:guardian-reads.test.ts · no GAP in these columns.
- **`GET /v1/reports/usage`**: Ow and OF t:usage-model.test.ts:315, p:B5, p:M2 · Co, Gu p:Q6c, p:Q6d · devices `403r` p:Q7 · no GAP in these columns.
- **`GET /v1/reports/web`**: Ow and OF t:usage-model.test.ts:315, p:B5b · Co p:Q6d · Gu `403p:social` p:Q6e, t:guardian-reads.test.ts · devices `403r` p:Q7 · no GAP in these columns.
- **`GET /v1/reports/wellbeing/:childId`**: Ow t:reports.test.ts:181 · OF t:reports.test.ts:249, p:B6 · Co, Gu p:Q6c, p:Q6d · devices `403r` p:Q7 · no GAP in these columns.
- **`GET /v1/social/events`**: Ow t:social.test.ts:222 · OF and devices t:social.test.ts:249, p:B9 (since F1) · Co p:Q6d · Gu `403p:social` p:Q6e, t:guardian-reads.test.ts · no GAP in these columns.
- **`GET /v1/content/searches`**: Ow, OF and devices t:content.test.ts:151, p:B7 (since F1) · Co p:Q6d · Gu `403p:social` p:Q6e, t:guardian-reads.test.ts · no GAP in these columns.
- **`GET /v1/digests/prefs`**: Ow t:reports.test.ts:271 · devices t:reports.test.ts:339 · Co, Gu p:Q6c, p:Q6d · no GAP in these columns.
- **`PUT /v1/digests/prefs`**: Ow t:reports.test.ts:306, t:digests-abuse.test.ts · Co, Gu p:Q6, p:Q6b · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/digests/send-now`**: Ow t:reports.test.ts:353, t:digests-abuse.test.ts · Co, Gu p:Q6, p:Q6b · devices `403r` p:Q7 · no GAP in these columns.
- **`POST /v1/me/push-token`**, **`DELETE /v1/me/push-token`**: Ow t:email.test.ts:326 · devices `403r` p:Q7 · GAP: Co, Gu.
- **`GET /v1/me/push-tokens`**: Co, Gu p:Q6c, p:Q6d · devices `403r` p:Q7 · GAP: Ow.
- **`GET /v1/blocklists`**: parent t:blocklists.test.ts:46 · device t:blocklists.test.ts:66 · Co, Gu p:Q6c, p:Q6d · no GAP in these columns.
- **`GET /v1/insights/apps`**: parent t:review-fixes.test.ts:101 · GAP: a device token.
- **`POST /v1/ws-ticket`**: Ow t:realtime.test.ts:76, p:L1 · Own dev. `403r` p:G6b · Co, Gu p:Q6c, p:Q6d · no GAP in these columns.
- **`GET /v1/ws`**: ticket flow t:realtime.test.ts:76, p:L1, p:L4, p:L5, p:L9 · `?token=` refused t:realtime.test.ts:117, :124, p:L6, p:L7, p:L7b · a guardian without `alerts`/`location` gets no `alert`/`location` frame while a co-parent does p:Q6f, t:realtime.test.ts (#404). · a socket opened before `logout-all` gets no further frame and is closed `4001` p:Q2c, t:realtime.test.ts (#414) · and is closed at once, before any frame, without the revoke signal reaching any socket p:Q2d, t:realtime.test.ts (#417).

**Closed by probe section Q, for the columns above:**

- **p:Q6 and p:Q6b:** a guardian and a co-parent invited with **no permissions** are refused on all 25
  `403p`/`403o` routes, plus the six device-only routes. The refusal is `403 permission_required`,
  `owner_role_required` or `device_role_required`. That closes the Co and Gu refusal cells listed as GAP
  above. The "with the permission → 2xx" half is still asserted only by p:N7 and the unit tests cited
  above. Adding it would need logins the probe can't afford (the `/v1/auth` bucket is 20 a minute, and the
  probe already uses it up).
- **p:Q6f** (ADR-0014 amendment decision 3, #402/#404): the no-permission guardian's live socket receives no
  `alert` and no `location` frame for its family's child, while the co-parent's socket (the control) receives
  both. Before #404 the guardian's socket got the whole alert row.
- **p:Q2c** (#414): the Revoked-session column for the live socket. The co-parent opens `/v1/ws`, then runs
  `logout-all`. Past the gateway's 5 s session cache, an alert is raised: the owner's socket (the control) receives
  it, and the co-parent's socket does not and is closed with `4001`. Q2 covers the HTTP routes; a socket is
  authorised at connect, so it needs its own row.
- **p:Q2d** (#417): the same sockets, read before Q2c's alert. `logout-all` closes the co-parent's socket with
  `4001` within 2 s and before any family frame, and the `session_revoked` control signal reaches no socket (the
  owner's included). Q2c alone can't see #417: #414's per-frame check closes the socket on the next frame anyway.
- **p:Q6e** (ADR-0014 amendment, #399/#401): the no-permission guardian is **refused** the eight gated reads
  with `403 permission_required` naming the permission (`alerts`; the three location reads; social events,
  searches, `/reports/web`, `/reports/activity`). The broad reads hold back the same data: `/v1/family/me`
  carries no `geofences`, and `/v1/reports/summary` carries no `topBlockedDomains`. Q6c now walks only the
  reads a guardian keeps, and Q6d (the co-parent) still walks all of them. The export is owner-only, so it
  moved from Q6c/Q6d to Q6/Q6b (#326).
- **p:Q6c and p:Q6d:** the same no-permission guardian and co-parent are **admitted** to the routes that
  name no permission (24 when this was written; since #401, 15 for the guardian and 23 for the co-parent) (the reads of their own family, by its real child and device ids, plus
  `POST /v1/ws-ticket`). This is the positive half for every Co and Gu cell that is a plain 2xx, and it costs
  no logins, because it reuses Q6's sessions. `404 no_pings` on `GET /v1/location/:childId/latest` counts as
  admitted: the guard passed and the family has no ping. It pins that #354's owner-only digest writes left
  the digest read open to every parent.
- **p:Q7:** a live device token is refused with `403 parent_role_required` on all 47 parent-only routes.
  That closes the Own dev. and Sib. dev. cells marked GAP on those routes.
- **p:Q8:** another family's owner is refused with `403 forbidden` on 16 family-scoped routes that name no
  permission, using this family's real ids. That closes the Other fam. cells marked GAP above.
- **p:Q9** (#354): outbound email can't be steered by a family. An 81-character `familyName` is refused at
  registration (Q9a), a digest list of six addresses is refused (Q9b), and an address that isn't a parent of
  the family stays `pending` and is left out of send-now (Q9c). The 21st invite of the day (429) is pinned by
  t:invites.test.ts only: reaching it from the probe would send 20 real invites on a deployed API.

**The mutant, measured** (`main@7b8e404`, local stack). With six guards removed at once, the probe exits 1.
Each Q check names the route whose guard was removed:

| Guard removed | Caught by |
|---|---|
| the device branch of the global hook, `server.ts:77-82` | Q1: `GET /v1/alerts -> 403 parent_role_required`, `GET /v1/family/me -> 403 …` and every other row that hook alone protected |
| the session branch of the hook, `server.ts:84-86` | Q2: `GET /v1/family/export -> 200`, `GET /v1/me/push-tokens -> 200`, `GET /v1/blocklists -> 200` and more |
| the whole preHandler of `GET /v1/me/push-tokens` | Q3: `-> 500`, Q4: `-> 200`, Q5: `-> 500` |
| `requirePermission("location")` on `POST /v1/location/geofences` | Q6 and Q6b: `-> 404 not_found` instead of 403 |
| `requireParent` → `requireAuth` on `GET /v1/family/export` | Q7: `-> 200` for a device token |
| `requireFamily` on `GET /v1/family/children/:id/consent` | Q8: `-> 200` for another family's owner |

With the guards restored: 178 passed, 0 failed, 0 x 429. The section paces itself on the limiter's
`x-ratelimit-remaining` and `x-ratelimit-reset` headers. That's about 430 requests, and the whole probe
went from about 80 s to about 3 minutes.

**Learned from the Q2 mutant** (four routes; Claude's re-run found the fourth). Only the global hook stops a
logged-out session on these four routes:

- `GET /v1/blocklists`, `GET /v1/insights/apps` and `POST /v1/family/invites/:id/accept`. Their guard,
  `requireAuth` (`middleware/requireFamily.ts:59-88`), checks a revoked `jti`, not the session version.
- `POST /v1/ws-ticket` (`gateway.ts:23-52`). It checks `isBearerSession`, device revocation and the role, but
  never the session version. With the hook's session branch removed, a logged-out owner token got a ticket
  (`-> 200`). That ticket opens the family's live socket, so this is the most sensitive of the four.

**Closed by F5** (`ahmed/2.7-hook-independent-sessions`). `requireAuth` (`middleware/requireFamily.ts:80-87`) and
`ws-ticket` (`gateway.ts:44-48`) now check the session version themselves, so these four routes no longer depend
on the hook alone. They're also unit-pinned, because the harness has no hook:
`test/blocklists.test.ts` and `test/realtime.test.ts`, each with a stale-`sv` parent token → `401 session_revoked`.

## 2. HMAC-signed device and service routes

These routes take no JWT, except `/v1/location/ping`, which accepts either. It is the only route listed twice: once in §1 for its JWT callers and once here for its signers. The caller is whoever signs
`X-FamilyShield-Signature`, and `lib/internalAuth.ts:151-216` decides which secret is accepted for which body.
Every one returns `401 invalid_signature` with a `reason` on failure.

| Route | Line | Own device secret, v2 | Sibling device secret | Other-family device secret | Global secret + known `X-FamilyShield-Caller` | Global secret, no caller | Replayed nonce | Timestamp off by more than 300 s | v1 signature (no timestamp) | Unpaired device | No signature | Consent |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `POST /v1/alerts/internal` | alerts 88 | 201, or 200 on a dedupe | 400 `cross_child_alert_forbidden` (`:109`) | 400 `cross_child_alert_forbidden` | 201 | 401 `global_secret_requires_service_caller` | 401 `replay` | 401 `stale_timestamp` | 401 `legacy_signature_disabled`, unless `INTERNAL_SIGNING_ALLOW_V1=1` | 401 `device_has_no_secret` (the row is deleted on unpair) | 401 `missing_signature` | 428 (`:120`) |
| `POST /v1/content/search-event` | content 94 | 201, or 200 if not flagged | 400 `cross_child_content_forbidden` | 400 | 201 | 401 | 401 `replay` | 401 `stale_timestamp` | 401 | 401 | 401 | 428 |
| `POST /v1/content/youtube-watch` | content 186 | 201, or 200 if not flagged | 400 | 400 | 201 | 401 | 401 `replay` | 401 `stale_timestamp` | 401 | 401 | 401 | 428 |
| `POST /v1/social/scan` | social 92 | 2xx | 400 `cross_child_forbidden` (`:111`) | 400 | 2xx | 401 | 401 `replay` | 401 `stale_timestamp` | 401 | 401 | 401 | 428 |
| `POST /v1/location/ping` | location 187 | 201 | 403 `cross_child_forbidden` / `device_mismatch` (`:249-254`) | 403 | 201 | 401 | 401 `replay` | 401 `stale_timestamp` | 401 | 401 | 401 `unauthorized` | 428 |

In the sibling column the sibling signs a body that names **this** child (or this device). A body naming
only a child is accepted from any of that child's devices (`internalAuth.ts:200-213`). A body naming a
device must be signed by that device's own secret (`:188-198`).

## 3. Auth and MFA routes (`routes/auth.ts`)

These are the routes that mint or consume credentials, so the columns above don't fit them. Each row says
which credential the route accepts and what it must refuse.

| Route | Line | Accepts | Must refuse |
|---|---|---|---|
| `POST /v1/auth/register` | 193 | anyone (rate-limited, 20/min) | a taken email (no account detail leaked) |
| `POST /v1/auth/login` | 218 | email and password, plus a TOTP code when MFA is on | wrong password and unknown email with the same `401 invalid_credentials`; MFA on with no code: `401 mfa_required`; MFA on with no bound secret: `401 mfa_reenroll_required`, with no token minted (`:234-239`) |
| `POST /v1/auth/mfa/enroll` | 405 | a live parent session, or an `mfa_recovery` token whose `jti` is live in Redis (`:372-396`) | other purposes; a session without the proof of `docs/SPEC.md`, "MFA and account recovery" (#894) |
| `POST /v1/auth/mfa/change-code` | | a live parent session and the password, only with two steps and no authenticator | every purpose token; a session alone; a number verified less than 24 hours ago |
| `POST /v1/auth/mfa/verify` | 444 | same as enroll | same |
| `POST /v1/auth/mfa/recovery-codes` | 489 | a live parent session (`requireJwt`, `:293-310`) **and** the account password or a current authenticator code, for every batch (hardening, osra-security#150; `test/mfa-recovery.test.ts`) | every purpose token; a session alone |
| `POST /v1/auth/mfa/recover` | 524 | password plus an unused recovery code | a used code; a wrong password |
| `POST /v1/auth/mfa/reset/request` | 665 | email and password | the same `401` as `/login` for an unknown email or wrong password; `409 mfa_not_enabled`, `409 no_witness`, `409 reset_already_pending`, `429 reset_limit_reached` |
| `POST /v1/auth/mfa/reset/confirm` | 765 | an `mfa_reset_confirm` token with a live `jti` | any other purpose; a reused or expired link |
| `POST /v1/auth/mfa/reset/witness` | 850 | `requestId` plus the 8-digit code from the child's device | a wrong code (5 attempts, then `401 too_many_attempts`); a request not in `mailbox_confirmed` |
| `POST /v1/auth/mfa/reset/approve` | 894 | a live session of an owner or co-parent in the requester's family, not the requester | another family: 403; the requester themselves: 403; a guardian: `403 role_not_allowed` |
| `POST /v1/auth/mfa/reset/cancel` | 920 | an `mfa_reset_cancel` token, or a witness session as for approve | other purposes; another family |
| `POST /v1/auth/mfa/reset/complete` | 992 | the requester's password after the 72-hour window | inside the window: `409 window_open`; a cancelled request: `409 request_cancelled` |
| `POST /v1/auth/mfa/reset/status` | 1123 | the requester's own credentials | another parent's `requestId`: `404 request_not_found`, byte-identical to an unknown id |
| `GET /v1/auth/mfa/reset/pending` | 1159 | a live owner or co-parent session | a guardian: `403 role_not_allowed`; no token: 401 |
| `POST /v1/auth/reset/request` | 1237 | an email | must answer the same for a known and an unknown email |
| `POST /v1/auth/reset/confirm` | 1286 | a `password_reset` token, once | reuse; any other purpose |
| `POST /v1/auth/token/refresh` | 1370 | a refresh token whose rotation record is current | a rotated (reused) refresh token: theft response, every session revoked |
| `POST /v1/auth/logout` | 1426 | anything (best-effort revocation) | — |
| `POST /v1/auth/password` (#716) | 1818 | a live parent session + the current password + (MFA on) a current TOTP or an unused recovery code; when the second step is a text message only (no authenticator bound), an unused recovery code and nothing else, because no text is sent here | every purpose token; a wrong current password `401 invalid_credentials`; MFA on without a valid code `401 mfa_required`, or `401 mfa_recovery_code_required` when no authenticator is bound (given only after the password matched); on success every session (the caller's included) is revoked and a fresh pair is returned |
| `POST /v1/auth/logout-all` | 1449 | a live parent session | every purpose token |

The MFA reset rows follow ADR-0031 (`docs/adr/0031-mfa-reset-family-witness.md`). The probe already walks
most of them as `O14`-`O28`, and the coverage pass will cite each one.

## 4. Questions raised, and the decisions on them

Claude ruled on all four on #329 (2026-10-23, comment `6366294192`, checked at `87709fb`).

| Question | Decision | Fix |
|---|---|---|
| Q1: parent-side writes to telemetry, activity, apps | **Not intended → finding F2.** Data the child's phone reports must come from the phone. The parent `202` was pinned to show family scoping held after #124, not because a parent needs to write | `requireDeviceRole` on all three routes. A parent gets `403 device_role_required`. The pins change with a reason, and `e2e.mjs:342-345` moves to the agent's token |
| Q2: guardian edits a child's profile | **Not intended → finding F3.** `birthYear` sets the age that risk scoring uses (`social.ts:123`, `content.ts:132`), so it's a rules decision | `requirePermission("rules")` on `PATCH /v1/family/children/:id` |
| Q3: parent location pings | **Not intended → finding F4.** A forged ping can trigger a routine that applies rules, and it falsifies the location history. No app sends one | `/v1/location/ping` takes a device JWT or HMAC only. A parent gets `403 device_role_required`. Probe G15 and G16 are superseded, G17 names its new error, and a device-token `device_mismatch` case stays asserted |
| Q4: `ws-ticket` and purpose tokens | **Fix for consistency** (not exposure) | `isBearerSession` before the role check, so a purpose token gets `401 unauthorized` |

All four fixes landed in **#331** (verified by Claude at `a21d0ef`, merged 2026-10-23). The cells above
show the statuses after that merge, marked with the finding that changed them: `403d (F2)`,
`403p:rules (F3)`, `403d (F4)` and `401 (Q4)`. Before #331 they were `202`, `200`, `201` (`403f` for
another family) and `403r`.

The questions as originally raised (line numbers as at `bbda837`, before #331 moved them):

- **Q1.** Any parent of the family (owner, co-parent or guardian, **with no permission**) can POST a device's
  telemetry, activity and app inventory (`devices.ts:392`, `:525`, `:571`). That's because
  `requireOwnDevice` lets every parent token through (`requireFamily.ts:248`). Is a parent-side write
  intended on these three agent routes? If not, the fix is the `requireDeviceRole` gate that `/push-token`
  already uses (`devices.ts:507`). The current behaviour is pinned on purpose for two of the three:
  `test/devices.test.ts:631-633` (telemetry) and `:677-679` (activity) assert a parent's `202` ("parents stay
  family-scoped"). So answering "no" means changing a pinned test, and the reason has to be recorded.
- **Q2.** `PATCH /v1/family/children/:id` (`family.ts:174`) names no permission and no owner check, so a
  guardian with no permissions can rename a child or change their birth year. Every other child-shaping
  write names `rules`, `location` or owner.
- **Q3.** A parent may `POST /v1/location/ping` on a device's behalf (`location.ts:237-243`) with no
  `location` permission. A ping drives geofence evaluation, and a geofence can carry a `routineId` that
  auto-applies routine rules (`location.ts:44`, `:170`). Should this route need `location`, or `rules` when the
  fence carries a routine?
- **Q4.** `POST /v1/ws-ticket` answers a purpose-scoped token with `403 parent_role_required`, not the
  `401` every other route gives (`gateway.ts:22-37`; no `isBearerSession` check). It's still refused, so
  this is consistency, not exposure.

## 5. Findings (not exploitable)

### F1. Probe checks B7 and B9 call routes that don't exist, so they can't fail

Both checks accept `403` or `404`, and both call a path the API never registered, so the router answers
`404` before any guard runs:

- `services/api/scripts/qa-probe.mjs:304-305` (as at `bbda837`; this PR replaces the check): B7 calls `GET /v1/insights/${kidA}`. The only insights route is
  `GET /v1/insights/apps` (`routes/insights.ts:33`).
- `qa-probe.mjs:313-314`: B9 calls `PUT /v1/digests`. The digest routes are `/v1/digests/prefs` and
  `/v1/digests/send-now` (`routes/digests.ts:48`, `:54`, `:71`).

What I ran (local stack, `main@bbda837`) and what it printed. The last call has **no token at all**:

```
GET /v1/insights/<id>:
{"message":"Route GET:/v1/insights/some-child-id not found","error":"Not Found","statusCode":404} [404]
PUT /v1/digests:
{"message":"Route PUT:/v1/digests not found","error":"Not Found","statusCode":404} [404]
same, no token at all:
{"message":"Route GET:/v1/insights/some-child-id not found","error":"Not Found","statusCode":404} [404]
```

So B7 and B9 pass whatever the guards do. It's the `AGENTS.md` §3 class of a check that cannot fail. A
sweep of all 262 `call(...)` sites in the probe against the 89 registered routes found no others, apart from
H1, whose 404 is deliberate:

```
calls: 262 routes: 89
line 304 GET /v1/insights/${kidA}
line 313 PUT /v1/digests
line 1449 GET /v1/does-not-exist-${stamp}
```

- **Cause:** the routes these checks named were renamed or never shipped. Insights has no child-scoped route
  at all.
- **Fix (approved by Claude on #329, 2026-10-23, and made in this PR):**
  - Redefine B7 as the cross-family check for a child-scoped read the B group doesn't cover yet:
    `GET /v1/content/searches?childId=<kidA>` with `tokenB` must be `403 forbidden`.
  - Redefine B9 the same way for `GET /v1/social/events?childId=<kidA>`.
  - Both assert the exact status and the `error` body, not `[403, 404]`.
  - Record the two redefinitions in `scripts/probe-gate-acks.json` as supersessions, not removals.
- **The mutant, measured.** With the `requireFamily` preHandler removed from `content.ts:266` and
  `social.ts:166`, the probe exits 1:

  ```
  FAIL  B7 flagged searches of another family's child are refused (403 forbidden) — got 200 {"items":[]}
  FAIL  B9 social events of another family's child are refused (403 forbidden) — got 200 {"items":[]}
  ```

  With the guards restored, both pass and the probe is back to 169/0:

  ```
  PASS  B7 flagged searches of another family's child are refused (403 forbidden) — got 403 {"error":"forbidden"}
  PASS  B9 social events of another family's child are refused (403 forbidden) — got 403 {"error":"forbidden"}
  ───────────  169 passed · 0 failed · 0 targets · 0 notes · rate limit: 0 x 429  ───────────
  ```

## 6. Still GAP after probe section Q

Probe section Q asserts every refusal column. These cells are still not asserted by any test or check (as
counted by Claude when verifying `d5218b9`):

- **Co-parent and guardian with the permission → 2xx.** This is the positive half of every `403p` cell.
  Today only p:N7 and the unit tests cited in §1a assert it. (The routes that name **no** permission are
  closed for Co and Gu by p:Q6c and p:Q6d.)
- **Owner 2xx** on `/v1/controls/children/:childId/pause` and `/resume` (the aliases) and on
  `GET /v1/me/push-tokens`.
- **Consent 428** on `POST /v1/devices/:id/telemetry`, `/activity`, `PATCH /v1/rules/:childId` and
  `POST /v1/devices/pair/claim`.
- **Other fam.** cells that Q8 can't walk, because they need a real id on a write:
  - `GET /v1/devices/:id/commands`, `…/commands/:commandId/ack` and `…/push-token`;
  - `DELETE /v1/devices/:id`;
  - `PATCH /v1/family/children/:id`, `POST …/consent` and `PATCH /v1/rules/:childId`.
- **A sibling device** on `GET /v1/devices/:id/commands` and `…/commands/:commandId/ack`.
- **A device token** on `POST /v1/family/invites/:id/accept` (expected 401).

**F5 (done in `ahmed/2.7-hook-independent-sessions`, not exploitable): defence in depth for the four hook-only routes in §1a.**
- **Change:** `requireAuth`, and `ws-ticket` after its role check, refuse a parent token whose session is no
  longer live (`isParentSessionLive` → `401 session_revoked`).
- **Tests:** unit tests on `GET /v1/blocklists` and `POST /v1/ws-ticket` with a stale-`sv` token. Those cells
  become unit-testable once the check no longer lives only in the hook.
- **Mutant:** delete the new line, and the test fails.

Exploitable findings go to Security → Report a vulnerability first, and stay out of this file until their fix
has merged.
