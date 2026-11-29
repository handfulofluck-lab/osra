### Parent app — the device card can pause one phone's internet (#1305)
- The card's "This device" grid gains a Pause internet / Resume internet control that posts
  `pause_internet` / `resume_internet` to `POST /v1/devices/:id/command`, so cutting one handset's
  network no longer cuts every device of the child. The child-wide control is unchanged.
- Both per-device toggles now share one resolver: the label flips only on an `acked` command, the
  newest command wins, and a queued one disables the control with the pending tooltip instead of
  looking idle.
- Five widget rows pin the new control: the POST body, the acked flip, the waiting state, newest
  wins, and that a device pause does not move the internet label.
