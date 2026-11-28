### Parent app — P-22's time zone row picks the family's zone (#1211)
- The family snapshot now parses `timezone` and `timezoneSource`, so the P-22 row names the zone
  ("Dubai (GMT+4)") instead of showing an offset alone. With no zone set it keeps the approved offset label.
- Tapping the row opens the same searchable city picker the digest preferences use; choosing a city writes
  `PATCH /v1/family/me {timezone}` and refreshes the family snapshot, so the row shows what the server
  accepted, not the value that was tapped.
- A failed save keeps the old zone and says "Couldn't update time zone. Check your connection and try
  again." (the existing approved string).
- No new user-facing strings and no new Arabic: the picker reuses the approved digest-preference labels.
- Deliberately not included: a server-side audit entry. `PATCH /v1/family/me` has no audit call and the API
  has no audit facility on this route; that line belongs in the server lane and is named in PR #1311.
