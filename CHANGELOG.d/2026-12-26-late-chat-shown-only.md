### API — a chat that is opened late doesn't notify a second time
- A phone may send `maybeReadBefore` with a line that stood in a chat when it was opened. When the server finds the same
  message and its alert from the last 48 hours, the line goes into that alert, unread and without a notification.
  Otherwise it notifies as before. No phone sends the field yet
  (ADR-0096, #1430).
