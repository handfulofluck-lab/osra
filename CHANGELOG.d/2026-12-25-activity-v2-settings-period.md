### API — the v2 activity upload follows the settings period
- An event of the v2 activity upload may carry `consentPeriod`. One from an earlier period is answered
  `discarded` with the reason `consent_period_ended`; the rest of the upload counts. The route is still switched off.
