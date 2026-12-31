# ADR-0051: Parent email verification without an account lockout

Status: accepted

## Context

Registration currently trusts the supplied mailbox and its `409 email_taken` response reveals whether an
address already has an account. A squatted address could otherwise accumulate paired children and sensitive
family data. The Monday-build decision on #1305 item 12 requires verification at sign-up while keeping the
ordinary app usable, and requires verified mail for co-parent invitations and user-initiated billing.

The design was reviewed publicly on #1305 and privately on osra-security#96. Claude approved the expanded
scope, including Codex's and Ahmed's additions, on 2026-11-29. The security constraints are part of the
contract: no account enumeration, no raw verification token in storage or logs, atomic single-use links,
bounded resend behavior, and no abrupt lockout of existing families.

## Decision

1. **Durable verification state and tokens.**
   - `Parent` gains nullable `emailVerifiedAt` and `emailVerificationRequiredAt` timestamps. The second
     records which accounts are subject to the new child-data/pairing enforcement; it does not fabricate
     proof for existing accounts.
   - A durable `EmailVerificationToken` stores only a unique SHA-256 token digest, parent id, creation,
     expiry (24 hours), and spent time. The raw 32-byte token exists only in the emailed link and the
     confirmation request.
   - Resend uses a per-parent cooldown and daily cap. A transaction locks the parent row, retires every
     outstanding link for that parent, and creates its replacement, so two concurrent resends cannot leave
     two active links. Retiring another account's or address's tokens is impossible.

2. **Registration gives one public answer.**
   - New and already-registered addresses receive the same accepted/verification-pending status and body;
     neither account state nor session material distinguishes them. The new parent can subsequently sign in
     with the chosen password and use the unverified portions of the app.
   - An existing owner receives a security notice that someone tried to register the address. Provider
     failure does not create a second account, reveal the existing state, or strand a new account without a
     resend path.

3. **Confirmation is explicit and atomic.**
   - The emailed link contains no parent id and opens a parent-facing confirmation page. An explicit POST,
     never the page GET, spends the token.
   - One transaction conditionally spends only an unexpired, unspent token and sets the matching parent's
     `emailVerifiedAt`. Concurrent or replayed submits cannot both succeed. Unknown, expired, retired and
     spent tokens produce the same public confirmation result.
   - Raw tokens and full links never enter application or infrastructure logs. The development console
     sender redacts this token; tests use a capture sender to inspect the actual link without logging it.

4. **Server enforcement is separate from the banner.**
   - `requireVerifiedEmail` returns `403 email_verification_required`; hiding a control is not enforcement.
   - Creating a co-parent invitation requires verified mail. Accepting **any** invitation, co-parent or
     guardian, requires it too, on every account (amended 29 Dec 2026). Acceptance is enforced in the shared
     `acceptInvite` path used by both the API and link-page entry points. The link page proves the mailbox
     itself: its secret goes out by mail alone, so the secret together with the account's password (and code)
     confirms the address. Opening the page, or the secret without the password, confirms nothing.
   - Only the owner's list of invitations carries ids and addresses; any other parent gets an empty list.
   - User-initiated purchase mutations require verified mail. Store notifications, reconciliation and other
     server-initiated entitlement handling remain unblocked.
   - For accounts with non-null `emailVerificationRequiredAt`, every route for a child requires verified mail,
     reading and changing alike (amended 29 Dec 2026 by the lead: add-child and direct enrollment included),
     and so do the live connection and the push address. One guard decides it from the registered route, in
     `requireVerifiedEmail.ts`; a new route under a covered path is covered without a word. Always open: the
     unauthenticated phone claim, Deny, taking back a consent, signing a phone off from pushes, and leaving
     (deleting the account or the family). Legacy accounts have null, receive the banner and resend option,
     and are not abruptly denied access to their existing children. Billing and invitations still use the
     verified-mail rule for every account.
   - `/v1/family/me` remains the bootstrap/banner response rather than returning 403. For a
     required-unverified account it includes the derived verification state but redacts child/device
     collections before per-child work; legacy accounts receive the full envelope. The Parent banner is
     non-blocking and offers resend until the server reports verified.

5. **Email change and recovery prove mailbox control.**
   - This build supplies a reset/invalidate helper for a future approved email-change flow: changing an
     address must clear `emailVerifiedAt`, set `emailVerificationRequiredAt`, retire outstanding verification
     links, and send a new link to the new address. No email-change endpoint or Parent UI is added now.
   - Password-reset/MFA-recovery mail remains available to an unverified address so its legitimate owner is
     not stranded. A successfully spent password-reset token or the mailbox-proof step of MFA reset proves
     mailbox control and marks that address verified. A recovery-code-only `/mfa/recover` flow and its
     notification email do not verify the address. This is not parental-consent verification; that separate
     record is unchanged.

6. **Live QA uses an explicit non-production fixture.**
   - An authenticated, staging-only operator route behind a server switch can mark a named test account
     verified or return its current link to that operator. The switch is classified FORBIDDEN in production
     by `scripts/check-production-taskdef.mjs`; no real path has a QA-account exemption.
   - Raw tokens still never enter logs. The fixture is disabled unless explicitly enabled outside production.
     Monday family testers use their real inbox through the existing sender instead.

7. **Verification is tested as a security boundary.**
   - Fail-first tests cover uniform registration responses, owner notification, capture-sender link content,
     token digest at rest, log hygiene, provider failure, expiry, replay, wrong-account/address isolation,
     resend invalidation, and two concurrent resends.
   - Route tests cover unverified and verified parents, both acceptance entry points for
     either role, user-initiated billing versus store callbacks, legacy migration behavior, pairing
     creation/Allow approval, unchanged phone claim/Deny, reads and changes of child data, the live
     connection, and the approved recovery-based verification points. Email-change tests exercise the helper only. Fixture tests cover disabled,
     production-forbidden, unauthenticated and operator-authorized behavior.
   - Parent widget tests prove the banner/resend states follow only the server value. No real email is sent
     by the test suite.

## Reasoning

A small durable token table separates mailbox proof from parental consent and survives process restarts.
The explicit confirmation POST prevents link prefetchers from spending the token. The separate
`emailVerificationRequiredAt` marker lets enforcement tighten for new or changed accounts without inventing
historical proof or locking legacy parents out of children they already manage.

Uniform registration answers remove the existing enumeration oracle while the security notice alerts the
real owner. Server-side guards, rather than hidden buttons, protect the sensitive operations. Allowing a
successful recovery token to verify the mailbox avoids a circular lockout while still requiring actual
mailbox control.

## Alternatives considered

- **Redis-only verification tokens:** rejected because restart/eviction could erase pending verification and
  complicate durable single-use proof.
- **Reusing account-deletion or parental-consent tokens:** rejected because those are different security
  lifecycles and would confuse their respective audit records.
- **Verifying every legacy row from its historical address:** rejected because it would fabricate evidence.
- **Immediately gating every legacy account's child data:** rejected because it would strand existing
  families. Legacy accounts still encounter the narrower billing and invitation restrictions.
- **Blocking recovery mail until the address is verified:** rejected because the legitimate mailbox owner
  could never recover the account. Successful recovery instead supplies the mailbox proof.

## Consequences and costs

- Registration no longer returns a session directly; the new parent signs in with the chosen password while
  verification remains pending. This is required for a genuinely uniform new/existing-address response.
- The Prisma migration and generated client must deploy before the new guards serve traffic. Existing rows
  need no fabricated backfill.
- More routes share one verification guard, so route-by-route coverage and reviewer security signoff are
  mandatory. The change is R3.
- A parent who loses access to both mailbox and recovery factors still follows the existing family-witness
  recovery policy; email verification does not replace it.
- Development console output no longer provides a clickable verification link. Local and test flows use the
  capture sender or an approved development fixture instead.

## Architecture signoff

Claude settled helper-only email change, the pairing approval boundary, and the authenticated staging-only
verification fixture in the #1319 review on 2026-11-29. No architecture question remains open for the
implementation plan.

## Evidence

Design and review record: #1305 item 12 and osra-security#96. Implementation evidence will be appended by
the completing PR with exact test counts, migration identity and reviewer receipts; no runtime verification
is claimed by this proposed design record.
