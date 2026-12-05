### Child Android, API and Parent app — all-source staging context (#1563)
- Staging test-family captures retain up to three redacted lines before and after flagged messages across all 14 monitored apps, including open and closed-chat captures. Uncertain identities receive isolated device-only source scopes without suppressing scans or alerts. Neon owns the separate SMS half of #1479.
- Context lines explicitly preserve `unknown` direction, and Parent renders them neutrally without inventing a Received or Sent label. Production context remains forbidden and no live setting changes.
