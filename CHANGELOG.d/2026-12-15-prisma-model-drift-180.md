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
  `prisma-erasure-and-id-defaults-db.test.ts` (erasure, NO ACTION refusal, DB-generated ids).
- Verified on synthetic PostgreSQL 16.4 in an isolated local run at `fd7d04ee1`: unchanged main
  `36663917f` shadow diff exited 2 with exactly the 19 agreed differences, the candidate exited 0 with
  no difference, and Vitest passed 38/38 (0 skipped), including the shadow-diff row and all ten
  synthetic database rows, with zero leftover `prisma_erasure_180_*` schemas. Hosted checks (CI with
  `osra_shadow_ci`, public PR) and the final PR number are still pending.
