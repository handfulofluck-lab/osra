### Added
- **The Parent app asks when the time zone on a child's computer was changed** (#1133). An alert and the child's page say
  what the computer says now and which zone bedtime and time limits still follow, with two buttons: keep the old
  zone, or use the new one. Every parent who may change this child's rules can answer, and the last answer counts. Without an
  answer the old zone stays. After "Keep", the child's page shows a quiet line with "Use" while the two clocks differ.
- Server: a computer reports what its clock says and what its rules follow with its check-in, and gets the zone a parent
  chose with its rules. New: `POST /v1/devices/:id/time-zone-answer`, and the tables `ComputerZone` and
  `ComputerZoneAnswer` (migration 0102). At most one alert an hour for each computer.
