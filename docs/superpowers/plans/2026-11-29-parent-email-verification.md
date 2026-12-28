# Parent Email Verification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add durable, single-use parent email verification with non-enumerating registration, safe legacy migration, bounded resend, explicit confirmation, and server-side enforcement for the approved operations.

**Architecture:** Keep verification in Postgres, separate from JWT sessions and parental consent. A small token library owns hashing, issue/supersede, resend accounting, atomic consumption and reset helpers; Fastify guards enforce policy while `/v1/family/me` remains the banner/bootstrap envelope. Flutter renders only server-derived state. A switch-gated authenticated fixture exists only outside production for QA.

**Tech Stack:** TypeScript, Fastify, Prisma/Postgres, existing email sender/templates and link-page helpers, Vitest, Flutter/Dart.

**Spec:** `docs/adr/0051-parent-email-verification.md`

## Global Constraints

- No new dependency; use existing Prisma, email, logging and localization patterns.
- Raw tokens exist only in the email and confirmation request; never in logs, URLs containing parent ids, analytics, Redis or plaintext token columns.
- Unknown/expired/retired/spent links have one public confirmation result; GET never spends a token.
- Legacy rows are not backfilled as verified and are not abruptly denied existing child data.
- `CONSENT_AI_IMPROVEMENT_VISIBLE` and its consent lifecycle remain separate from mailbox verification.
- The QA fixture requires authentication and `STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED=true`; the variable is FORBIDDEN in production.
- No real email, AWS, production or device access belongs to implementation tests.
- Every behavior change starts with a failing test; mutants are restored immediately after being caught.

## Review Focus

- Duplicate-address registration and unique-constraint races must return the same 202 body without credentials.
- Concurrent resend/confirm/withdrawal/reset operations must not leave two live links or contradictory parent state.
- A legacy account must keep existing child reads while remaining blocked from billing and new co-parent invitations.
- `/v1/family/me` must preserve the banner/bootstrap while redacting child/device collections for required-unverified accounts.
- Recovery-code-only `/mfa/recover` must not mark an address verified; actual password-reset/MFA-reset mailbox proof must.
- The production task-definition gate must reject the QA fixture switch even when its value is `false`.

---

### Task 1: Verification schema and token library

**Files:**
- Modify: `services/api/prisma/schema.prisma`
- Create: `services/api/prisma/migrations/0051_email_verification/migration.sql`
- Create: `services/api/src/lib/emailVerification.ts`
- Modify: `services/api/src/lib/accountDeletion.ts`
- Modify: `services/api/test/helpers.ts`
- Test: `services/api/test/email-verification.test.ts`

**Interfaces:**
- Produces: `issueEmailVerificationLink(parentId, client?) -> Promise<{ rawToken: string; expiresAt: Date }>`,
  `consumeEmailVerificationToken(rawToken, client?) -> Promise<"verified" | "invalid">`,
  `resetEmailVerificationForAddressChange(parentId, client?) -> Promise<void>`, and
  `dropEmailVerificationLink(parentId, client?) -> Promise<void>`.
- `Parent` gains nullable `emailVerifiedAt` and `emailVerificationRequiredAt`; `EmailVerificationToken` stores `id`, `parentId`, unique `tokenHash`, `expiresAt`, `usedAt`, `createdAt`, with cascade and `[parentId, createdAt]` index.

- [ ] **Step 1: Write failing schema/library tests.** Pin digest-only storage, 24-hour expiry, supersession, malformed/unknown/replay/expired equivalence, two concurrent confirmations yielding one winner, resend cooldown/cap, and parent/family deletion cleanup. State the missing-function/schema mutant for each.
- [ ] **Step 2: Run RED.** `pnpm --filter @familyshield/api exec vitest run test/email-verification.test.ts`; expect missing schema/module assertions, not fixture errors.
- [ ] **Step 3: Implement the additive schema and smallest library.** Use `randomBytes(32)` and SHA-256, transaction-locked parent state for resend, conditional atomic spend plus parent update, and no raw-token logging. Add token rows to the existing explicit deletion maps and mocked model list.
- [ ] **Step 4: Run GREEN.** Repeat Step 2 plus `test/account-deletion.test.ts`; expect all pass and G1–G3 still pass.
- [ ] **Step 5: Commit.** `feat(api): add durable parent email verification tokens`.

### Task 2: Uniform registration, email templates and resend

**Files:**
- Modify: `services/api/src/routes/auth.ts`
- Modify: `services/api/src/lib/email/templates.ts`
- Modify: `services/api/src/lib/email/index.ts`
- Modify: `services/api/src/lib/parentConsent.ts` only if the existing registration transaction needs the new parent fields
- Test: `services/api/test/auth.test.ts`, `services/api/test/email-verification.test.ts`, `services/api/test/register-consent.test.ts`

**Interfaces:**
- Consumes: Task 1 issue/drop helpers and existing `getEmailSender()`/template `shell()`.
- Produces: registration `202 { accepted: true, verificationRequired: true }` with no session or account details; authenticated `POST /v1/me/email-verification/resend`; verification and existing-owner-notice bilingual templates.

- [ ] **Step 1: Write failing route tests.** New and duplicate registrations return byte-equivalent public bodies/status, with no credentials; unique races cannot reintroduce enumeration; new parents can still log in; existing-owner notice is sent; provider failure leaves the account usable and drops the unsent token; two concurrent resends leave one current link; per-account resend answers reveal no address/account existence and cooldown/cap state is account-scoped; development console/log fixtures expose no raw token or full link.
- [ ] **Step 2: Run RED** on those files and confirm failure is the old `201`/token/`409` behavior or missing resend route.
- [ ] **Step 3: Implement minimal registration/resend flow.** Preserve dummy-hash timing work, family/parent/consent transaction and existing consent semantics. New accounts receive `emailVerificationRequiredAt=now`; existing accounts are not modified. Send only after commit and never roll back registration because mail failed.
- [ ] **Step 4: Run GREEN** with the same files plus `test/email-localization.test.ts`; expect all pass.
- [ ] **Step 5: Commit.** `feat(api): make registration non-enumerating and resendable`.

### Task 3: Explicit confirmation, recovery proof and reset helper

**Files:**
- Modify: `services/api/src/routes/linkPages.ts`
- Modify: `services/api/src/routes/auth.ts`
- Modify: `services/api/src/lib/emailVerification.ts`
- Test: `services/api/test/link-pages.test.ts`, `services/api/test/email-verification.test.ts`, `services/api/test/auth.test.ts`

**Interfaces:**
- Consumes: Task 1 consume/reset helpers and existing no-store/no-referrer/link-page conventions.
- Produces: opaque-token confirmation GET+POST flow; reset helper clears verification, sets the required marker and retires old links. No new email-change endpoint/UI is added.

- [ ] **Step 1: Write failing tests.** GET spends nothing; explicit POST verifies once; dead-token cases render identically; password-reset and the actual MFA-reset mailbox step mark the address verified and retire old links; recovery-code-only `/mfa/recover` does not; the email-change helper clears and invalidates without exposing a route.
- [ ] **Step 2: Run RED** and verify the failures name the missing behavior.
- [ ] **Step 3: Implement the minimal transactionally safe confirmation/recovery wiring.** Preserve current sessions/MFA contracts and never log token-bearing URLs.
- [ ] **Step 4: Run GREEN** on the same files plus `test/mfa-reset.test.ts` and `test/mfa-recovery.test.ts`.
- [ ] **Step 5: Commit.** `feat(api): verify parent email through explicit confirmation and recovery`.

### Task 4: Server enforcement and safe bootstrap

**Files:**
- Modify: `services/api/src/middleware/requireFamily.ts`
- Modify: `services/api/src/routes/devices.ts`, `invites.ts`, `linkPages.ts`, `billing.ts`, `family.ts`, `alerts.ts`, `location.ts`, `rules.ts`, `controls.ts`, `reports.ts`, `social.ts`, `content.ts`, `realtime/gateway.ts`
- Modify: `packages/shared-types/src/index.ts`
- Test: `services/api/test/email-verification.test.ts`, `pairing.test.ts`, `invites.test.ts`, `link-pages.test.ts`, `billing.test.ts`, `guardian-reads.test.ts`, `realtime.test.ts`

**Interfaces:**
- Produces: `requireVerifiedEmail` returning `403 email_verification_required`; a required-account predicate using `emailVerificationRequiredAt != null && emailVerifiedAt == null`; Parent API exposes derived `emailVerified` and `emailVerificationRequired` booleans.
- Pairing code creation and parent Allow approval are guarded; unauthenticated phone claim, safe-direction Deny, add-child and direct enrollment are unchanged. Both co-parent accept entry points use shared `acceptInvite`; guardian behavior is unchanged. User-initiated billing is guarded, store callbacks/reconciliation are not.

- [ ] **Step 1: Write failing table-driven route tests.** Cover strict operations for required and legacy unverified accounts, verified pass, legacy child-read pass, required-unverified child-read refusal, unchanged device/guardian/safe-direction behavior, and no Play/store mutation on refusal. Pin `/family/me` redaction plus banner fields and websocket ticket/open-socket reset behavior.
- [ ] **Step 2: Run RED** on the named suites and confirm the new cases fail before the guard exists.
- [ ] **Step 3: Implement the shared predicates/guards and bootstrap projection.** Do not gate legal/consent, auth, digest, invite-list or static public routes. Return redacted child/device collections before per-child work, not a 403 that would remove the banner.
- [ ] **Step 4: Run GREEN** on all named suites and `test/family.test.ts`.
- [ ] **Step 5: Commit.** `feat(api): enforce parent email verification at sensitive boundaries`.

### Task 5: Parent registration outcome, banner and resend

**Files:**
- Modify: `apps/parent-app/lib/providers/auth_provider.dart`, `features/auth/create_account_screen.dart`, `api/models.dart`, `features/dashboard/dashboard_screen.dart`
- Modify: `apps/parent-app/lib/l10n/app_en.arb`, `app_ar.arb` and generated localizations through `flutter gen-l10n`
- Modify: `apps/parent-app/test/fake_api_client.dart`
- Test: `auth_provider_test.dart`, `register_errors_test.dart`, `onboarding_test.dart`, `localization_test.dart`, layout/widget suites covering the dashboard

**Interfaces:**
- Consumes: Task 2 uniform registration response and Task 4 server booleans/resend route.
- Produces: check-inbox registration outcome without assuming authenticated tokens; non-blocking banner/resend; verification-restricted child-data state rather than a false "no children" state.

- [ ] **Step 1: Write failing Flutter tests.** Registration handles 202 without tokens; old-server absence of the new booleans does not show a banner; unverified banner/resend/loading/error/retry states follow the server; verified clears it; restricted data is not rendered as an empty family. Add EN/AR, light/dark and 320 px/200% frames.
- [ ] **Step 2: Run RED** on the named tests and confirm missing response/model/banner behavior causes the failures.
- [ ] **Step 3: Implement using existing API/provider/banner patterns and Bureau-approved copy only.** Regenerate localization; do not hand-edit generated output.
- [ ] **Step 4: Run GREEN** with the named suites, then `flutter analyze` and full `flutter test` before review.
- [ ] **Step 5: Commit.** `feat(parent): guide parents through email verification`.

### Task 6: Staging-only QA fixture and harnesses

**Files:**
- Modify: `services/api/src/routes/auth.ts` or a focused existing staging route module
- Modify: `scripts/check-production-taskdef.mjs`
- Modify: `services/api/scripts/qa-probe.mjs`, `services/api/scripts/e2e.mjs`
- Modify: `docs/TESTING.md`, `docs/SPEC.md`, `README.md`
- Create: `CHANGELOG.d/2026-11-29-parent-email-verification.md`

**Interfaces:**
- Produces: authenticated `POST /v1/staging/email-verification/verify` for the current test parent only, enabled only by `STAGING_EMAIL_VERIFICATION_FIXTURE_ENABLED=true` outside production. No arbitrary account selector and no raw-token echo are required.

- [ ] **Step 1: Write failing fixture/gate tests.** Disabled and unauthenticated calls fail; an authorized non-production current account becomes verified; `NODE_ENV=production` or an equivalent deployment signal refuses the fixture even when enabled; production task definitions reject the switch even as `false`; raw tokens remain absent from logs. Update probe/e2e registration setup to log in after 202 rather than expecting registration tokens, replacing obsolete duplicate-409 expectations.
- [ ] **Step 2: Run RED** for the fixture/gate and harness assertions.
- [ ] **Step 3: Implement the smallest switch-gated route and harness changes.** Add the production classification/selftest and document exact local/staging procedures and limitations.
- [ ] **Step 4: Run GREEN** for `test/email-verification.test.ts`, production-taskdef selftests/source scan, probe-integrity and harness syntax checks. Run live probe/e2e only against an isolated approved local/staging stack with synthetic accounts, then clean every created row/cache key.
- [ ] **Step 5: Commit.** `test(api): cover email verification and its staging-only QA fixture`.

### Task 7: Whole-branch verification and review

**Files:**
- Modify only files whose own tests found a defect; document every result in the PR.

**Interfaces:**
- Consumes: all preceding task interfaces; no new behavior.

- [ ] **Step 1: Run all gates on one frozen head.** `pnpm --filter @familyshield/api run build`; full API Vitest; live isolated probe/e2e when the fixture stack is available; `flutter analyze`; full Flutter; docs links; workflow lint; conflict/PIN/key scans; changelog gate.
- [ ] **Step 2: Run targeted planted faults.** Remove atomic single-use spending, the legacy exemption, and production fixture prohibition one at a time; each must fail its named regression, then restore and rerun the clean control.
- [ ] **Step 3: Publish exact-head evidence.** State counts, skips, cleanup, unverified live rows, and no-AWS/no-real-email boundaries. Move out of draft only when green.
- [ ] **Step 4: Obtain independent reviews.** Codex performs cross-family verification; Ahmed provides the R3 security key; UI/UX and Arabic Bureaus review the actual Parent/email copy and frames. Claude checks ADR/roadmap alignment. No author self-verification or red-gate merge.
