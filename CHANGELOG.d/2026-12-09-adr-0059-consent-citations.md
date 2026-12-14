### Docs — the sign-up consent decision is ADR-0059, and the tree now says so (#845)
- The consent ADR is filed as `docs/adr/0059-sign-up-consent-choices.md`, because `main`'s 0043 is "Bounded Mac
  infrastructure metadata access". Comments, the production task-definition guard's reason text,
  `services/api/.env.example`, ADR-0050, the Terraform comment and earlier changelog fragments now cite ADR-0059.
  No behaviour, name or test assertion changes.
- Not changed: migration `0036_parent_consent_events/migration.sql` keeps its "ADR-0043 D2" header, because Prisma
  checksums applied migrations; the ADR records that it means ADR-0059. The parent app's `lib/` comments and
  `services/api/src/lib/consentCopy.ts` are left for a follow-up, because touching them asks for UI/UX and Arabic
  Bureau lines for a comment-only change.
- ADR-0059 now says `marketing_email` exists only to be refused: marketing is never offered, and the API rejects it
  with `consent_purpose_not_offered`.
