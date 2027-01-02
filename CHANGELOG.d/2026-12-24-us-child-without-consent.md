### Added
- **A US child under 13 is deleted when the parent's consent does not come within 30 days (#1372), switched off.** With
  `US_CONSENT_DELETION_ENABLED=1`, adding such a child stores a date 30 days ahead, and an hourly job then removes the
  whole child profile with the name and the date of birth. The tick box in the app is not this consent; the payment
  and notice step (#1477) is, and it is not built yet. A child who turned 13, moved out of the US rule or ever had a
  phone is kept. A child corrected to under 13 later never gets a date. The production check refuses the switch until
  #1477 is live and the 30-day text is published. The parent is told before (see
  `2027-01-02-message-before-child-deletion.md`).
  After a restore from a backup, a consent given since then still counts, and after a gap in the record every wait starts again.
