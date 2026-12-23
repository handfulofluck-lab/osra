### API and infrastructure — Google Play access without a Google key (#685)
- The API proves its own AWS role to Google and gets a one-hour token for one service account. The path that
  read a service-account key is removed, so no Google key is stored for payments.
- `PLAY_WIF_PROVIDER` and `PLAY_SERVICE_ACCOUNT_EMAIL` replace `PLAY_SERVICE_ACCOUNT_SECRET_NAME`.
- Terraform gains `play_billing` and `apple_iap`, both off by default, and a role with no AWS permission for a
  stack that has no other. Production refuses `play_billing`
  until the exit service makes these calls with its own role.
- Setup steps for Google Cloud, Play Console and App Store Connect are in `infra/terraform/README.md`.
