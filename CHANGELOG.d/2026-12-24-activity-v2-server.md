### Server: a phone can send late site visits and lock periods again without storing them twice (#1912)
- New route `POST /v2/devices/:id/activity` (ADR-0068). Every event has an ID and gets its own answer, so a phone that
  never saw the reply can send the same upload again and each event is stored once.
- A phone can also report how many events it had to drop while it was offline. A repeated report counts once.
- Two new tables (`ActivityEventReceipt`, `ActivityGapCounter`), without site names or lock details. Receipts are deleted
  after 8 days, and both go when the phone or the child is removed.
- Switched off: `ACTIVITY_V2_ENABLED` is 0 and production refuses it. The Android part follows. The first version of the
  route is unchanged.
