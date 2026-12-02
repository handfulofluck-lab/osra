### Parent app — Remove device is hidden for guardians without device permission (#1414)
- A guardian whose permissions do not include `devices` no longer sees the per-device Remove action, avoiding a generic 403 failure after confirmation. Guardians with `devices`, owners and co-parents keep the action.
- Regression tests cover both permission cases and existing deletion, cancellation, refusal, Arabic and small-screen behavior.
