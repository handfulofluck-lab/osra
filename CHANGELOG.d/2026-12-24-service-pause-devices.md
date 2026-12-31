### Added — a paused family's devices are told, and a locked one is released, switched off (#2024)
- The rules answer says `service: "paused"` with its version and has nothing switched on, so today's apps stop too.
- A device that is locked or has no internet is released at its next check-in, also after days offline or after a command that failed or ran out before the pause.
- SOS works during a pause and never asks about the plan. Its fresh place is put on the alert and not kept elsewhere. Ringing, check-in and removal with the parent PIN go on.
- `GET /v1/family/entitlement` says whether protection runs, when an announced pause begins and when the last one ended.
- What an older app still sends about the child is answered with success and dropped.
- A phone that was away is told again.
- Parents still hear during a pause that OSRA was uninstalled, a phone was replaced or its data was cleared.
- An open SOS takes the newest usable place of an upload, paused or not: one from a wrong phone clock no longer blocks a good one.
