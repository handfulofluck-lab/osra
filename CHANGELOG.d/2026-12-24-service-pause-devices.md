### Added — a paused family's devices are told, and a locked one is released, switched off (#2024)
- The rules answer says `service: "paused"` with its version and has nothing switched on, so today's apps stop too.
- A device that is locked or has no internet is released at its next check-in, also after days offline.
- SOS works during a pause and never asks about the plan. Ringing, check-in and removal with the parent PIN go on.
- What an older app still sends about the child is answered with success and dropped.
