### Parent app — Family plan screen, off by default (#620, #621, #622)
- Settings, Family plan: what the family has, the store's own prices, Subscribe, Restore purchases and a link to
  manage or fix the payment in the store. Only the family owner can buy.
- Before the store's sheet opens the app reads the plan again and checks that the email is confirmed. A payment
  our server has not confirmed yet says so and cannot be paid twice.
- Home warns every parent before and while a failed payment pauses the service.
- Off until `--dart-define=OSRA_PLAN=true`. The build gains the stores' purchase libraries either way.
