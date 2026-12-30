### Changed
- Server restore-record DB test (`restore-record-db.test.ts`): on top of `#2528`'s `checkLookAgainFiles` envelope and bare-year checks, assert that a `birth_date_changed` action is present with an empty `detail` (`{}`) and that no action's `detail` carries a `birth`/`dob` key (even with a non-date or unrelated value), with unit mutation controls (#2496).
