### Fixed
- Child Android: time on OSRA's block, lock and other enforcement screens no longer counts toward the daily screen-time limit, so extra time a parent grants is not used up while the child waits on "Daily limit reached" (#1554, Karim's 3 Dec decision). Child Home and other OSRA screens still count (#1442).
- A replaced enforcement screen's late pause or destroy no longer untracks the new screen of the same class (tracked per activity instance; Codex review on #1555).
