### API — a chat that is opened late in Telegram and the other apps doesn't notify a second time
- The server remembers which phone's notification told a concerning message, for 48 hours. One line of the open chat with
  the same name and the same words may use that once: it goes into the first alert, unread and without a notification.
  Everything else notifies as before (ADR-0096 §8, #2549, migration 0112). WhatsApp keeps its own rule.
