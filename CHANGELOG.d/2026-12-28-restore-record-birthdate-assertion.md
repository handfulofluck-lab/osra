### Changed
- Server restore-record DB test (`restore-record-db.test.ts`): replaced the bare `"2014"` substring check (which could collide with random hashes/IDs) with the full birth date (`2014-05-06`), and added explicit assertions that `birth_date_changed` records an empty `detail` and that no sealed record field names a date/year of birth.
