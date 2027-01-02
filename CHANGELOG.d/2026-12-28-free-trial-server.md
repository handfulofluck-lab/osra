### API — free trial, server part, off (#2484)
- A family gets 14 days without a payment method when the owner confirms the
  email address, once. A purchase ends them. With a second switch the first device needs a plan, a running trial or a
  grant. A tool gives today's test families a grant. Both switches are off and not allowed in production yet.
- While the trial is on, `GET /v1/consent-copy` sends `freeTrialDays`, so the sign-up screen can say what they are.
- The free days don't count as a plan somebody pays for: a parent who has them can still accept an invitation to another
  family. Once they have run out they don't keep a family protected whose payment failed.
