### Parent sign-in — a pasted code longer than six digits is refused, not quietly trimmed (#1896)
- The authenticator-code and texted-code fields in `apps/parent-app/lib/features/auth/login_screen.dart` no
  longer truncate a pasted code at six characters before the exact-length check. Pasting seven or more
  digits left a valid-looking six-digit code in the field, which could be submitted and waste a
  sign-in attempt (found in the offline synthetic acceptance run, tracked with the review in the
  private repo).
- Both fields keep the full input visible (`MaxLengthEnforcement.none`); the six-digit guard runs before
  any request on auto-submit and on Verify, and a short or overlong code shows the existing
  wrong-code line on the field without sending anything. Six valid digits still auto-submit once;
  editing the field clears the error.
- Tests: a seven-digit Arabic-Indic paste on the authenticator step and a seven-digit Extended
  Arabic-Indic paste on the texted-code step send zero requests; short and mixed-script six-digit rows
  pass; the mutant is the old truncating field.
