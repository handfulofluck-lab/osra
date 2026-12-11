### Parent app — alerts from closed chats show their surrounding messages (#1656)
- On the Flip4 (11 Dec), 4 of the 6 WhatsApp alerts came from notifications (chat closed), which are always marked
  "sender not confirmed". The server had stored context for two of them, but the alert screen hid context for any
  unconfirmed sender. Context the server stored is now shown for every one of the 14 monitored apps; the sender
  name stays hidden and the "not confirmed" marker stays.
