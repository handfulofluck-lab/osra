# ADR-0052: Parent phone-code 2FA (SMS second factor)

- **Status:** accepted (`#1305` item 13; approved by Claude in `#1305#7252357600`, rebalanced to Antigravity in `#1305#7253318054`)
- **Date:** 2026-11-29
- **Reviewers:** Codex, Ahmed (R3 security key), Claude (lead)

## Context

Parents need an optional phone-code (SMS) second factor for accounts that do not enrol an authenticator app (TOTP), and verified parent phone numbers also unlock SOS SMS delivery (`#1316`). SMS is weaker than TOTP (SIM swap, carrier interception, SMS pumping cost), and AWS sandbox spend is capped at US\$1/month (with US\$20/month as the outer staging budget).

## Decision

1. **Additive schema (`0050_phone_code_2fa`):**
   - `Parent` gains nullable `phoneNumber` (normalized E.164, **not globally unique** — login identifies the parent by email + password), `phoneVerifiedAt`, and `mfaSmsEnabled` (`default(false)`). Responses expose only `maskedPhone` (last 2–3 digits) and booleans — never the full number.
   - New durable `PhoneVerificationChallenge` table holds `id`, `parentId`, `purpose` (`link_phone` | `change_phone` | `login`), `targetPhone`, `codeDigest` (64-char hex HMAC-SHA256 keyed digest), `expiresAt`, `attempts`, `lockedAt`, `usedAt`, `invalidatedAt`, and `createdAt`.
   - Registered in `FAMILY_SCOPED_DELETES` and `PARENT_SCOPED_DELETES` so account/family deletion erases every challenge row.
2. **Challenge-bound keyed digest & constant-time verification:**
   - Codes are 6-digit random decimals stored only as an HMAC-SHA256 digest bound to `v1:<challengeId>:<parentId>:<purpose>:<targetPhone>:<code>` keyed by a server secret separate from the challenge database (`SMS_CODE_HMAC_SECRET`, with HKDF-separated fallback in dev/test).
   - Verification uses `crypto.timingSafeEqual`. After 5 wrong guesses, the challenge is **locked** (`lockedAt` set), not merely counted.
   - An **account-wide attempt budget across resends** (`sms:2fa:acct-attempts:<parentId>`, default 10 failures / 15 min) ensures replacing a code never replenishes guesses.
   - Issuing a new challenge atomically invalidates prior open challenges for `(parentId, purpose)`.
3. **No downgrade from TOTP & session revocation on factor/phone changes:**
   - Enrolled TOTP (`mfaEnabled && mfaSecret != null`) ALWAYS takes precedence at `/login`; a parent cannot bypass enrolled TOTP by choosing SMS at login, nor enable/disable SMS or change a verified phone without strong re-auth (valid TOTP code whenever TOTP is enrolled).
   - Enabling or disabling SMS 2FA, or changing an already-verified phone number, revokes all other sessions atomically (`Parent.sessionVersion` increment + push-token retirement + refresh retirement + `session_revoked` realtime signal, matching `#1252`).
   - Changing an already-verified phone number requires re-auth + code to the **new** number, sends notices to the **old** phone number and the account email (`phoneChangedEmail`), and revokes sessions.
   - TOTP recovery (`/mfa/recover`) and TOTP reset (`/mfa/reset/complete`) disable `mfaSmsEnabled` too (`mfaSecret: null, mfaSmsEnabled: false`) while preserving `phoneNumber` + `phoneVerifiedAt` for deliberate re-enrolment behind re-auth.
4. **Login flow & recovery when SMS is unavailable:**
   - Wrong email or password returns `401 invalid_credentials` and **never sends an SMS**.
   - An SMS-only MFA account (`mfaEnabled && mfaSmsEnabled && !mfaSecret`) receives a short-lived (5 min) single-use password-bound login challenge and **`401 mfa_sms_required`** + `{ challengeId, maskedPhone, expiresAt, recoveryOptions: ["recovery_code", "mfa_reset"] }` with **zero** access/refresh tokens. Only `POST /v1/auth/login/sms-verify` atomically spends the challenge and mints the session.
   - When `SmsSender` returns `disabled`, `temporarily_failed`, or `permanently_failed`, `/login` returns **`401 mfa_sms_unavailable`** with `deliveryStatus` and `recoveryOptions: ["recovery_code", "mfa_reset"]`, preserving one-time recovery codes (issued automatically when SMS 2FA is enabled if no live batch exists) and email/witness MFA reset (`ADR-0031`).
5. **Shared `SmsSender` seam & SMS-pumping controls:**
   - Uses `services/api/src/lib/sms/index.ts` (`SmsSender.send({ to, body }): Promise<SmsResult>`, closed result set `accepted | temporarily_failed | permanently_failed | disabled`, default `DisabledSmsSender`, zero AWS calls/types and zero codes or full destinations in logs/errors).
   - Enforces country prefix allow-list (`SMS_ALLOWED_COUNTRIES`), 60 s per-parent resend cooldown, per-parent daily send cap (counting link, change, and login challenges), global daily send cap, 15-minute spike alert log (`[security:sms-spike]`), and fail-closed in-process fallback (expired-only pruning + fail-closed saturation) during a Redis outage.

## Alternatives considered

- **Bare SHA-256 hash of 6-digit code:** Rejected — a 6-digit space (10^6) is trivially brute-forced offline if the challenge table leaks; a challenge-bound keyed HMAC digest using an out-of-DB secret removes offline recovery.
- **Allowing SMS as a login fallback for TOTP accounts:** Rejected (Ahmed `7247488442`) — weakens TOTP accounts to SIM-swap level.
- **Globally unique phone numbers:** Rejected (Kimi `7247408830`) — parents authenticate by email + password, and shared/recycled family numbers must not create account-enumeration or lock-out vectors.

## Consequences

- **Good:** Parents without an authenticator app can protect accounts with 2FA; verified phones are stored cleanly for SOS SMS (`#1316`) and lock-screen emergency call; zero AWS coupling or PII leakage in logs.
- **Costs:** Requires R3 additive migration (`0050_phone_code_2fa`) and dedicated secret (`SMS_CODE_HMAC_SECRET`) in production Secrets Manager; live carrier SMS delivery waits on Codex's Frankfurt SNS adapter and UAE sender registration (sandbox capped at US\$1/month); Parent Flutter UI screens for phone linking/SMS 2FA are tracked separately from this API PR.

## Amendment 2026-12-27: a code for deleting the account on the web (#2379)

A parent whose second step is a text message could not finish the web deletion page: it asked for an authenticator code. Ahmed agreed to this way on 26 Dec 2026, with six conditions, on #2379.

- `purpose` gains `delete_account`. The code goes out only after the mailed link and the password are right, only to the phone the parent signs in with. It signs nobody in and proves no phone number, and no other code deletes an account.
- The digest is bound to the mailed link as well (`<challengeId>:<link id>`), and a new link invalidates the open code. The challenge also keeps the sessions version whose password was checked.
- It lives 10 minutes, never longer than the link. The send limits, the five tries for each code and the account-wide budget of ten wrong codes in 15 minutes are the ones above, and they count this purpose too.
- A phone number verified less than 24 hours ago gets no code (`recentSecurityChange`, the same check as the other security changes).
- One unused recovery code works in place of the message, with the password. Wrong recovery codes on this page count in the same budget.
- An account with an authenticator still needs its code. A text message never replaces it.

## Amendment 2026-12-28: seven days when nothing else is left (#2400)

An owner can have two steps on and no second step left: no authenticator, no phone for a code, no recovery code, no paired child device and no other owner or co-parent. The page above then had no way to delete the family. Karim agreed on 28 December 2026 to a wait of seven days, Ahmed set seven conditions on #2400.

- The mailed link and the right password start the wait. The conditions are checked at the start, then every five minutes and right before the deletion. If one doesn't hold any more, the request ends at once and nothing is deleted. A password, phone number or second step changed during the wait always ends it, however long ago that was. The owner reads which kind of change it was, the other parents only that it has ended.
- Not within seven days after a changed password, phone number or second step. OSRA has no way to change the email address.
- Emails and push messages at the start, in the middle, a day before and at the end, to every parent. One text message to the stored number at the start. The wait goes on when the text message fails, but doesn't start without the first email.
- Every signed-in parent, a guardian too, sees it in the app and can cancel without a password until the last minute. The owner's emails have a cancel link. When another parent cancels, the owner's email and the page behind the link say so. Starting to delete and cancelling are one conditional update each, so only one happens.
- **After another parent has cancelled a request, the next one waits 14 days, with one reminder more, and only its owner or support can stop it** (Karim, 28 December 2026). Otherwise one parent could keep the owner from ever deleting the family. The other parents read that, with the address of support. The request after that one is a normal one again.
- Nothing is deleted less than 24 hours after the last reminder went to the owner. If it could not be sent, the time moves; after another seven days without it the request ends.
- An authenticator that is set up is not replaced by this wait. For a lost one, see the next amendment.
- **After a restore from a backup every open request ends** and the parents get the email that it was stopped. A parent may have stopped it since the backup. The job starts only after the server has compared its database with the restore record.
- The row holds ids and times only and is removed 12 months after the outcome, like a reset request, or with the family.

## Amendment 2026-12-28 (2): 14 days when the authenticator is lost (#2400)

An only parent who lost the phone with the authenticator, and has no recovery code and no paired child device, had no way to delete the family. Karim agreed on 28 December 2026 to a wait of 14 days for them.

- "Lost your authenticator?" stands on the deletion page of every account with an authenticator. The mailed link and the right password lead to the offer, or to one page that doesn't say what is missing.
- It is offered only when there is no recovery code, no paired child device and no other parent of any role, and when none of the password, the second step, the phone number, the parents or the devices changed in the last 14 days. `Family.membersChangedAt` holds the day a parent or a paired device last left, also by accepting an invitation, or a co-parent became a guardian. The server checks all of it again every five minutes and right before the deletion.
- **It ends as soon as anybody still signed in uses the account.** Every request with a live session counts, also one the app makes by itself. A refused request doesn't.
- Emails and text messages at the start, in the middle and a day before. The first one already says that the authenticator is passed over and how to stop it. The text message goes to the stored number and only warns.
- The owner can cancel with the link in every email, and support can stop it.
- It only deletes. It never opens a session, and it never changes the password or the second step.

## Amendment 2026-12-30: a code for a new authenticator and new recovery codes (#894)

A parent who signs in with text-message codes adds an authenticator, or makes new recovery codes, with the password and one of two things: a code sent to the phone they sign in with, or one unused recovery code.

- `purpose` gains `change_authenticator`. `POST /v1/auth/mfa/change-code` sends it, only after the right password. It signs nobody in and proves no phone number, and no other code counts here. The message says what it is for.
- It belongs to the session that asked, lives 10 minutes and works once. A new one ends the open one. It ends too when the account's sessions end or the number changes.
- A phone number verified less than 24 hours ago gets no code. The recovery code works at once.
- No new limit: the send limits, the five tries for each code and the budget of ten wrong codes in 15 minutes are the ones above. Wrong proofs count together with those for an authenticator (#894).
- An account with an authenticator still needs its code. A text message or a recovery code never replaces it there.
- After a recovery or a reset nothing is asked twice: those have their own token.
- The API goes out before the Parent app. An older Parent app sends the password alone and gets `401 reauth_required` for these two steps until it is updated. The new app sends the password alone to an API that doesn't know the route yet.
