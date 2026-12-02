### Parent app — the device card carries one lock and one internet control (#1305)
- The card's "This device" grid gains a Pause internet / Resume internet control that posts
  `pause_internet` / `resume_internet` to `POST /v1/devices/:id/command`, so cutting one handset's
  network no longer cuts every device of the child.
- The child-wide internet action is gone from this card (the home child card keeps it), so every
  control here reaches one handset only.
- The Pause/Resume device pair is retired: it sent a whole-phone block under a word now reserved for
  the internet and duplicated Lock/Unlock. One Lock/Unlock pair remains, with the existing keys.
- The resolver behind both per-device toggles flips the label only on an `acked` command, lets the
  newest command win, and disables the control with the pending tooltip while one is queued; the
  per-device waiting line now follows the internet commands too.
- Tests: the U59 rows and their resolver group go with the removed control; new rows pin the single
  Lock/Unlock pair, the absent Pause device wording, the absent child-wide action and the one scope
  label; the U60 grid, Arabic and reachability rows move to the new card.
