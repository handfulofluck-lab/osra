### Child app (Android) — a finished calls-and-texts step says so, and MIUI's still-off switch is named (#1287)
- The agreement screen no longer hides the optional calls/texts section once both permissions are held;
  it shows the Bureau's done line, `✓ Calls and texts: on` / «✓ المكالمات والرسائل القصيرة: مفعّلة».
- The MIUI background pop-up step now names the second switch when the OS still reads `10021` as denied
  after the parent's tap: the step stays open and shows the Bureau's warning under the action, instead of
  looking idle. A readable denial is still never overridden by the parent's confirmation.
- Both lines are the Bureaus' verbatim copy (7245961000, and the Arabic follow-up on #1301); a new
  wiring row pins the two keys and the exact Arabic bytes.
