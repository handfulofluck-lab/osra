### Security — the server refuses request bodies with far too many entries (#637)
- A JSON body with a list of more than 5,000 entries, or more than 100,000 values in total, is answered with
  `413 too_many_items` before any route reads it. The largest batch our own routes accept has 1,000 entries.
