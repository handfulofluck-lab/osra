### Parent app — Family plan screen, off by default (#620, #621, #622)
- Settings, Family plan: what the family has, the store's own prices, Subscribe, Restore purchases and a link to
  manage or fix the payment in the store. Only the family owner can buy.
- Before the store's sheet opens the app reads the plan again and checks that the email is confirmed. A payment
  our server has not confirmed yet says so and cannot be paid twice.
  Nothing can be bought while an earlier purchase that the store handed over is still being checked.
- Home warns every parent before and while a failed payment pauses the service.
  It also warns in the last 7 days of a plan that will not renew, and once a plan has ended. A parent who is not
  the owner is told to ask the owner.
- Off until `--dart-define=OSRA_PLAN=true`. A link to the screen opens Settings until then. The build gains the stores' purchase libraries either way.
