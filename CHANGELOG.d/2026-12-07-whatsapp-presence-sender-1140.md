### Android child — WhatsApp capture keeps presence and sender identity separate (#1600)
- Rejects the reported `online` presence notification before it can create a concern or retain tracker state, while allowing a real message with MessagingStyle or conversation identity (#1140).
- Uses each MessagingStyle sender first, then the conversation title, then the notification title; Bundle arrays retain sender, text and timestamp together.
- Debug staging authorization applies to every eligible line before tracker state; conversation scope stays explicit and separate from sender attribution (`osra-security#129`). Four new regressions failed against the old behavior (`47 tests, 4 failures`) and the focused capture class then passed **47/47 in both Full and Play**.
- Regression coverage proves fail-before/pass-after for the presence row, conversation fallback and per-line senders. Live WhatsApp delivery and additional localized presence labels remain separate acceptance work.
