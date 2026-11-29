### API — AI-training opt-in at sign-up behind a switch, and the `checkbox_attestation` consent method (#1305 F1/F2)
- **F1.** ADR-0043 box 2 (`ai_improvement`) can now be offered, behind the server switch
  `CONSENT_AI_IMPROVEMENT_VISIBLE` (off unless exactly `true`; forbidden in production by
  `scripts/check-production-taskdef.mjs` while counsel's amendment keeps it parked). With the switch on,
  `GET /v1/consent-copy` serves a second, optional box with the legal pack's English text and its own hash;
  sign-up with `aiImprovement: true` writes a second `ParentConsentEvent` row (`ai_improvement`, `granted`,
  `app_signup`) in the same transaction as the account; `PUT /v1/me/consents/ai_improvement` records a grant or a
  withdrawal; `GET /v1/me/consents` lists the parent's current choice. With the switch off, new grants are
  still refused by name, but an existing grant can always be withdrawn and immediately purges that parent's
  training samples. `aiImprovement` false or absent never writes a row.
- Sync, vote withdrawal and AI-consent withdrawal serialize on the same parent row lock; sync re-reads consent
  after locking so an in-flight write cannot recreate a sample after withdrawal.
- Box 2 also serves the Arabic Language Bureau's approved Arabic text, labelled `locale: "ar"` and hashed
  independently. The Arabic is Bureau-approved, not counsel-approved; any English revision needs fresh Arabic review.
- `CONSENT_TEXT_VERSION` stays `signup-v1`: box 1's words did not change, and bumping it would send every
  existing parent back to the re-accept screen.
- **F2.** `POST /v1/family/children` (inline consent) and `POST /v1/family/children/:id/consent` accept
  `method: "checkbox_attestation"` — the parent ticks the guardian box and the app shows no method picker. The
  four older values stay accepted for apps in the field. `ConsentRecord.method` is a String column, so there is
  no migration.
