### API — asking Apple again when a purchase notice got lost (#815)
- The same job as for Google, with one read of the subscription's status. Off until `APPLE_RECHECK_ENABLED=true` and an In-App Purchase key are set.
- A refund that Apple took back stays taken back, whatever an older answer says. A long queue in one store leaves room for the other.
- The production check refuses that key on the API: only the closed exit may hold it.
- After a restore from a backup every running App Store plan is asked about again too, as for Google.
