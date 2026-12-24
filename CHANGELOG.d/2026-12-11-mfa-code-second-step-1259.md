### Parent app — the authenticator code is asked for on its own step, only when the account needs it (#1259)
- The sign-in screen no longer shows the "Authenticator code" field and its "Only if two-step verification is
  on" helper. Parents without two-step verification sign in with email and password only.
- When the account has two-step verification on, the server's answer opens a second step: "Enter your 6-digit
  code", one code field (auto-submits at six digits), **Verify**, "Lost your authenticator?" and "Use a
  different account". A wrong code shows "That code didn't work. Enter the newest code from your app." under
  the field, clears it and keeps the parent on the step.
- Five new strings in all 7 languages (`mfaLoginStepTitle`, `mfaLoginStepBody`, `mfaLoginVerify`,
  `mfaLoginBack`, `mfaLoginCodeWrong`); `mfaCodeLabel` and `mfaCodeHelper` are removed. No server change: the
  API already answers `mfa_required` when a code is needed. Tests: `login_mfa_step_1259_test.dart` (seven
  behaviour rows with mutants, 24 frame rows).
