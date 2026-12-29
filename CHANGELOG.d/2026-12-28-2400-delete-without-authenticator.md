### Added

- **Deleting the family when the authenticator is lost (#2400, ADR-0052).** An only parent without recovery codes and without a connected child's phone can ask for it on the web page. OSRA waits 14 days, warns by email and text message at the start, in the middle and a day before, and stops the deletion as soon as anybody still signed in uses the account.
