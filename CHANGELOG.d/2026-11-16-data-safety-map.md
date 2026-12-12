### Release — the Data Safety form's answers, taken from the code (`docs/test-guides/DATA-SAFETY.md`)

- Play asks, per data type, what is collected, where it goes and whether it can be deleted. The answers now exist
  in the repository with the file and line each rests on, so the person filling the console form can check a row
  by opening a file instead of trusting a summary.
- Refreshed against `main` on 8 Dec 2026: every citation re-checked, stale line numbers and claims corrected
  (site names are host-only and off by default, only flagged messages are stored, email goes through SES or
  Resend), and rows added for on-screen chat capture (Play and Full), WhatsApp open-chat capture, notification
  capture, SMS and call-log rows, WhatsApp calls, searches, blocked-site counts, SOS location, installed apps,
  diagnostics, push tokens, email verification and parent votes.
- Refreshed again against `main` on 12 Dec 2026: line numbers moved to today's code, and rows added for what
  merged since 8 Dec: the family time zone (and screen time counted by the family's calendar day), who wrote a
  flagged line (sent or received), and which app build each phone and each parent's install runs.
  After a reviewer's check the SOS location row says 30 days (the coordinates leave the alert then; the alert
  stays a year), the direction row names both places it is kept, and rows were added for saved places and
  purchase history.
- It records the **flavour split** that decides the form: SMS, call log and notification access are Full-only
  (`src/full/AndroidManifest.xml`), while the accessibility service, and with it chat-text and search reading, is
  in both builds.
- It lists the collections that exist behind a switch that is **off** and refused in production: site names,
  3-before / 3-after message context and the AI-training opt-in (`TrainingFeedbackSample`).
- **Nobody has signed it.** It is written for review and says so; the last section lists what it cannot settle
  (processor wording, the Full build's own declaration, Google SDK disclosures, acceptance by review).
