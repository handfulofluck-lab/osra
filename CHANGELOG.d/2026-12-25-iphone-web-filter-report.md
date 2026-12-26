### Server: an iPhone can report that it blocks adult websites (#2288)
- The iPhone's report takes one new field: Apple's adult filter is in use, and how many blocked and allowed sites fit
  (at most 50 each). `GET /v1/devices` shows it to the parent. A report without it clears it.
