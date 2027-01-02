### Added
- **The parent is told before a US child under 13 without consent is deleted (#1372), switched off.** Seven days before
  the day, the family gets an alert in the app and every parent who can consent gets an email, in the seven languages.
  Both name the child, the day in the family's time zone and what the parent can do. Nobody is deleted before every such
  email was taken by the email provider and seven days have passed since. An email that fails is tried again every hour,
  and the deletion waits for it. The seven days are a proposal; the legal thread decides.
- **Two alarms for that job (#1372).** One failed run rings, and so do two hours without a completed one. The Terraform
  variable `us_consent_deletion_enabled` (off) switches the job and both alarms together. No migration.
