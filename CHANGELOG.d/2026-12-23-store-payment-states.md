### API — the family plan follows the store's payment state (#620, #622)
- A payment that has not cleared, a renewal on account hold and a subscription paused in the store give no
  plan until the store takes the money. The store's grace period still does. Nothing is unpaired.
- `GET /v1/family/entitlement` also answers `status` and `auto_renews`, so the app can tell a family that
  needs to fix a payment from one that never had a plan.
- A purchase is acknowledged only while it is what gives the family its plan, and verify answers the stored
  state. A refunded or replaced purchase never grants again, in whatever order the store's notices arrive.
- A plan change made in the store is bound to its family from the store's own notice and retires the
  purchase it replaces. Two overlapping paid plans are logged, with no refund and no message.
- Migration `0071_refunded_purchases` adds two tables. No feature is gated: `PREMIUM_FEATURES` stays empty.
