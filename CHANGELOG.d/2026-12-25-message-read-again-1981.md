### Fixed — a message that is read again after a restart is stored and told once (#1981)
- After a restart the phone reads the messages that still lie in its notifications again. The server stored such a
  message a second time and the parent got a notification although nothing new had arrived.
- `/v1/social/scan` takes two optional fields, `messageAt` (the message's own time) and `messageIndex` (its place among
  equal lines of that time). The same message is then answered as before, without a second entry, count or push. If its
  alert never went out, the repeat still raises it. This also holds for an uncertain chat, as every message preview is
  sent. Without a time nothing changes.
- Migration 0095 adds two columns to `SocialEvent`. The phone's half follows in the next build.
