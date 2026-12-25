### API — a message or search sent again after a lost reply counts once (#1603, ADR-0089)
- `/v1/social/scan` items and `/v1/content/search-event` may carry `eventId`, the phone's own ID for the item. A repeat
  gets the first answer: no second check, entry or count.
- While the first request is still running the reply is 503 `try_again`. An ID used for other content is refused with
  `event_id_reused`.
- New table `UploadReceipt` (migration 0097) without words, sender, app or kind of concern. Rows go after eight days.
  Today's phones send no ID, so nothing changes for them.
