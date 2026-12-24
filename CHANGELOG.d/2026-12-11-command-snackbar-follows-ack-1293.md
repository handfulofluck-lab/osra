### Parent app — the "queued" snackbar follows the command instead of staying on "not confirmed" (#1293)
- After Lock, Unlock, Ring and the other per-device commands, the snackbar still starts as "… queued for
  <device> — the device has not confirmed it yet." When the phone acknowledges that exact command, the same
  snackbar changes to "Confirmed by device" with a check icon; if the phone refuses it, to "This device couldn't
  apply the change" with an error icon. It never says confirmed before the ack (#969).
- It waits up to 30 seconds for the phone, shows the answer for 4 seconds, and always dismisses on its own. A
  new command replaces the snackbar of the previous one. Applies on the child page, the family map and Location.
- No new strings. Tests: `command_queued_snack_1293_test.dart` (seven rows with mutants) and 24 frame rows.
