### API — uploads carry a reference to the family's settings period
- The rules a child phone reads now hold `consentPeriod`, an opaque reference. Social scan items, positions, activity
  events and usage windows may carry it back. An item from an earlier period is refused with `consent_period_ended`,
  which is final: the phone deletes it and does not retry.
- An item without the reference is judged by its own time, and one without a time is accepted as before.
