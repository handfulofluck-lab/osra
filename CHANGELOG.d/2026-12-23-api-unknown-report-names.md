### API — a name the server does not know no longer costs the whole device report (ADR-0080)
- An unknown permission or feature name with an allowed value is removed and only counted, in normal use and during
  pairing. A bad value or more than 10 unknown names still refuses the report.
- The pairing claim stores the checked report instead of the raw one.
- The release order stays the same: server first, then the phones.
