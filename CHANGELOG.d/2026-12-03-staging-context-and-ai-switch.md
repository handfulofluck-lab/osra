### Changed
- Staging: flagged-message context (3 before / 3 after, ADR-0053) is now switched on for test families, on the API (`SOCIAL_MESSAGE_CONTEXT_ENABLED`) and in the staging Child Full APK (`OSRA_SOCIAL_MESSAGE_CONTEXT`). It did not show in the 2 Dec test because both switches were off (#1479).
- Staging: the AI-improvement opt-in (`CONSENT_AI_IMPROVEMENT_VISIBLE`) is shown in every pre-launch test and is on only when the parent consents (#1472, Karim 3 Dec). Both stay forbidden in production.
