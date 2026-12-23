### API — App Store purchases and renewal notices (#621)
- `POST /v1/billing/apple/verify` takes the signed purchase from the iPhone app; `POST /v1/billing/apple/notifications`
  takes Apple's server notices, so renewals, grace, failed payments, refunds and endings reach the plan with no
  app open. Both are checked against Apple's pinned root certificate. No Apple key is stored.
- A refund is remembered per paid period for Apple, which keeps one purchase id through every renewal. The purchase
  row names its period (migration `0072_purchase_periods`), so a refund or its reversal changes only that period.
- New settings: `APPLE_IAP_BUNDLE_ID`, `APPLE_IAP_APP_ID`, `APPLE_IAP_ALLOW_SANDBOX`. Without them both routes answer 503.
- The production task check now also applies value rules to launch settings; before, it only checked they were present.
