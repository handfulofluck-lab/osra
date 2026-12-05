### Child Android, API and Parent app — all-source staging context (#1479)
- Staging test-family captures retain up to three redacted lines before and after flagged messages across all 14 monitored apps, including closed-chat notifications, and across SMS. Uncertain identities receive isolated device-only source scopes without suppressing scans or alerts.
- Context lines explicitly preserve `unknown` direction, and Parent renders them neutrally without inventing a Received or Sent label. Production context remains forbidden and no live setting changes.
