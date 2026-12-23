### API — asking Apple again when a purchase notice got lost (#815)
- The same job as for Google, with one read of the subscription's status. Off until `APPLE_RECHECK_ENABLED=true` and an In-App Purchase key are set.
- The production check refuses that key on the API: only the closed exit may hold it.
