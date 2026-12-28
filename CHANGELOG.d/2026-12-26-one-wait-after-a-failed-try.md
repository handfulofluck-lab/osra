### OSRA Kids for Android: after a failed try the phone waits once, for every way of sending
- When messages can't be sent because the connection or the server fails, nothing asks the server again before the wait is over: 2 seconds at first, 60 at most. Before, only new messages waited.
- A restart of the app keeps the wait. When the server names a longer time (`Retry-After`), that counts, 15 minutes at most.
- When the phone is online again or a pause is over, the messages go at once, unless the server named a time.
