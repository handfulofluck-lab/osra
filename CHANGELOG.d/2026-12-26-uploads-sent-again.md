### API — alerts right after a new settings period, and uploads sent again
- `helpline_visit` and `install_request` may carry `capturedAgoMs`, the time since they happened by the phone's running
  clock. With an earlier `consentPeriod` they are still taken when that puts them at least two minutes into the present
  period. Every other kind stays refused.
- Positions, calls, texts and used minutes that a phone sends again after a lost answer are stored once, also when both
  copies arrive at the same moment: the server stores one upload of a device at a time.
