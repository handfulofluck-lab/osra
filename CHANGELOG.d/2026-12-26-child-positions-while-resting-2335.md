### OSRA Kids for Android: positions no longer wait while the phone rests (#2335)
- The phone now also decides on sending its positions when a new one arrives and when a contact with the server ends.
  Before, only a check every minute did, and that check stands still while the phone sleeps. In a night on a real phone
  the positions were taken every 10 minutes, but the pauses between uploads were up to 55.6 minutes.
- No new alarm and no new wake: the phone sends when something else has it awake.
- The rules stay: about every 10 minutes at rest, once a minute on the move, one upload at a time, nothing while consent
  is paused. At these moments an upload may go up to one minute early, because the next chance can be far away.
- Commands and rules never wait for a position.
- Tested with unit tests only. A second night on a real phone is still to come.
