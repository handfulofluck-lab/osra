### Production's API asks the exit service about Google Play purchases (#685, #637)

- With the closed exit on, `osra-production-exit` checks a purchase, confirms it to Google and fetches Google's public
  keys. The API has no route to Google and cannot sign in there.
- Google must trust the exit's own role, which has no AWS permission. Production refuses `play_billing` without
  `closed_exit`, and the output with the role to trust is now `play_billing_role_arn`.
- A question that Google does not answer, or a purchase that could not be confirmed, rings. Payments can take at most
  half of the exit's places, so they never hold up an SOS.
