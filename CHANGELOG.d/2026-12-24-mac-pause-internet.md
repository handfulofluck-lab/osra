### Mac: Pause internet, from the parent's command to the filter's answer (#990)
- `pause_internet` and `resume_internet` are acknowledged only when the filter says it holds that policy. Without an answer they stay unacknowledged and the request is kept, so a Resume is never lost.
- A pause, or a new blocked site, also ends connections that are already open.
- OSRA's server, the helplines, address look-ups and the home network stay reachable. A pause ends by itself after 24 hours (the iPhone's rule), checked by the filter as well as the daemon.
- A Mac that is removed from the family, or unpaired, is released: nothing stays paused or blocked.
- Shared iPhone code: a shield outcome can be `pending`, which is not acknowledged. The iPhone never returns it.
- Still reported `unavailable` until the signed row on the test Mac passes.
