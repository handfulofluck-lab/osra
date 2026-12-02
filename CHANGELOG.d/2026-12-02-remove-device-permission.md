### Parent app — Remove device is hidden without device permission (#1414)
- A guardian or co-parent whose permissions do not include `devices` no longer sees the per-device Remove action, avoiding a generic 403 failure after confirmation. Owners and non-owners with `devices` keep the action, matching the API's `requirePermission("devices")` rule.
- Regression tests cover guardian and co-parent permission cases plus existing deletion, cancellation, refusal, Arabic and small-screen behavior.
