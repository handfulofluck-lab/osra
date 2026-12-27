### API — a chat that is opened late doesn't notify a second time
- A phone may send `maybeReadWithinMs` with a line of an open chat that it may have read before. When the server finds the same
  message and its alert from the last 48 hours, the line goes into that alert, unread and without a notification.
  Otherwise it notifies as before.
- `capturedAgoMs` with a message says how long ago the phone read it. A flagged message keeps that time (`capturedAt`)
  and the message's own time (`writtenAt`, from `messageAt`), migration 0104, and `GET /v1/social/events` returns both. No phone sends either field yet
  (ADR-0096, #1430).
