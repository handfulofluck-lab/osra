### Added
- **Parent app (`#1515`, `#1292`):**
  - Added a labelled **Mark as reviewed** (**Mark all as reviewed** when multiple) action to the Home P-07 safety alerts card (`_HomeSafetyAlertsCard`) calling `POST /v1/alerts/:id/ack` so every parent's Home clears immediately, while keeping **Review** non-acknowledging.
  - Added a labelled **Mark as reviewed** button (`AlertAcknowledgeButton`) on non-social alert detail screens (`_GeneralAlertDetailBody`) and on P-15 alert details that have no social vote footer, keeping the social **Concerning / Not concerning** vote as the review action for social alerts with a source event.
  - Replaced the bare `✓` icon on child-page alert cards (`AlertTile`) with the same clear labelled **Mark as reviewed** button that disables and switches to **Reviewed** once pressed so a second press does nothing.
  - Added English and Arabic l10n strings (`alertMarkReviewed`, `alertMarkAllReviewed`, `alertReviewed`) and widget tests covering EN/AR, 320 px / 200% text scale, and idempotent double-tap prevention.
