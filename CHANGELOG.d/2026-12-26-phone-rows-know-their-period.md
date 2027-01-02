### Android child app: what a phone collects while it is offline waits up to seven days
- Places, calls and texts, app use, searches and the alerts about a visit to a help service wait up to seven days, like
  messages do since #2348. A pause keeps them, a final end, an unpairing or a new pairing deletes them at once.
- At most 25,000 places and 2,000 searches wait. When there are more, the oldest go first.
- Each waiting item names the pairing, the settings period and the plan number it was collected with (ADR-0099). It goes
  only to that pairing.
- Uploads go out in requests of at most 500 places or calls. All of them go in one run, the newest places first.
- An item that the server refuses, or can't finish right now, lets the others go on.
- A chat line and a search keep one ID over all tries, so the server counts them once.
- Alerts about a visit to a help service and about a new app say how long ago it happened.
- When a parent switches a kind of search off, the waiting ones are deleted, also when it is switched on again at once.
- The first start after the update deletes what waited from the version before.
