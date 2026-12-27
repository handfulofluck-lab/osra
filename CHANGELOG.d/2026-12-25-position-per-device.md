### API — the newest position of each device, and notices that name the device (#2230, part 2)
- `GET /v1/location/:childId/latest` gives a parent `latestByDevice` next to `latest`: one position per paired device.
  Today's apps read `latest` as before. A child's phone gets the answer it always had.
- When the child has more than one device, a notice about a place names it: "Left School · Galaxy Tab", with the name as
  the param `device`. With one device nothing changes. No migration.
