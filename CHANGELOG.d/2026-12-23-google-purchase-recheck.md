### API — asking Google again when a purchase notice got lost (#815)
- A family that paid gets its plan back even if Google's notice never arrived. Off until `PLAY_RECHECK_ENABLED=true`.
- A notice that arrives while Google is being asked always wins, whatever time it carries.
- A failed call to Google is logged with a fixed reason, never with the address asked, which holds the purchase token.
- `family_purchases` keeps the store reference encrypted for this (migration `0080_purchase_recheck`).
- Log line `billing.recheck` counts asked, repaired, unchanged and unresolved. Repaired and unresolved are also metrics.
