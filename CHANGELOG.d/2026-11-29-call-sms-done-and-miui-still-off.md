### Child app (Android) — a finished calls-and-texts step says so, and MIUI's background pop-up switch is named (#1287, #1340)
- The agreement screen no longer hides the optional calls/texts section once both permissions are held.
  It shows the Bureau's done line, `✓ Calls and texts: on` / «✓ المكالمات والرسائل القصيرة: مفعّلة».
- At large text sizes, the full progress message stays above the done line and Finish button while the
  family rules remain scrollable.
- The MIUI background pop-up step now names the second switch when the OS reports `10021` as denied.
  The step stays open and shows the warning under the action, including on the first visit. A readable
  denial is still never overridden by the parent's confirmation.
- The done line follows the Bureaus' wording on #1301. The MIUI line follows the updated English and
  Arabic wording on #1340. A wiring test checks the keys and Arabic text.
