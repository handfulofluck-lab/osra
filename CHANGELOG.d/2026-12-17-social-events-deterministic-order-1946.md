### API — deterministic tie-breaking on Social vault list (#1946)
- `GET /v1/social/events` now orders by `[{ createdAt: "desc" }, { id: "desc" }]` before applying `take: limit`, matching `GET /v1/alerts` so events sharing a timestamp keep a stable, deterministic cutoff across refreshes.
- Added behavioral route coverage across all six storage permutations of tied timestamps and a newer low-ID event, verified against both single-field and swapped-order negative controls.
