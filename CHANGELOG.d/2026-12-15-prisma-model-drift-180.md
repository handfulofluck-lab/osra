### API — Prisma model matches the applied migrations for nine UUID defaults and ten foreign keys (osra-security#180)
- `services/api/prisma/schema.prisma` now uses `@default(dbgenerated("gen_random_uuid()"))` for the
  Alert, Child, ConsentRecord, Device, Family, Geofence, LocationPing, Parent and RuleSet ids, and
  declares the delete actions the applied migrations already enforce: `Cascade` for Alert.childId,
  ConsentRecord.childId, Device.childId, Geofence.childId, LocationPing.childId, LocationPing.deviceId
  and RuleSet.childId; `NoAction` for Child.familyId, Parent.familyId and ConsentRecord.parentId.
- Model only: no new migration, no applied migration edited, no database change, no runtime behaviour
  change. The database keeps the intended retention and erasure behaviour.
- New tests: `services/api/test/prisma-drift-guard.test.ts` (offline guard over the 19 declarations),
  and opt-in database suites `prisma-drift-guard-db.test.ts` (shadow-diff zero differences with a dedicated `osra_shadow_*` URL; CI provisions `osra_shadow_ci` and fails closed when missing) and
  `prisma-erasure-and-id-defaults-db.test.ts` (erasure, NO ACTION refusal, DB-generated ids). Not run
  yet in this local draft; the database suites await the authorized test database.
