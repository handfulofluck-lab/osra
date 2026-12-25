### API — a pause by the age or time zone rule starts a new settings period
- When the age or time zone rule closes a child whose consent stays valid and opens it again, the phone gets a new
  `consentPeriod`. What an offline phone collected before or during the pause is refused with `consent_period_ended`.
- The same holds for a child whom a 13th birthday opens.
