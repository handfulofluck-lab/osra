### Changed
- **The sender's name leaves a message alert after 90 days (#2378, ADR-0097).** The name or number of the sender or chat
  goes together with the message text. The alert stays for up to 12 months with its app, kind, level, time and count.
  Raising `RETENTION_DAYS` no longer extends message texts, calls or text messages past 90 days.
