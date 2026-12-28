-- Hot-path indexes found by the 29 Nov 2026 load test (T1, 1,000 families, ~170 req/s):
-- pg_stat_statements showed full scans on these foreign keys taking ~60% (Geofence alone) of all DB time,
-- with Postgres at 99% CPU. Tables are small before launch, so a plain CREATE INDEX is fine here.
CREATE INDEX "Geofence_childId_idx" ON "Geofence"("childId");
CREATE INDEX "Device_childId_idx" ON "Device"("childId");
CREATE INDEX "Child_familyId_idx" ON "Child"("familyId");
CREATE INDEX "Parent_familyId_idx" ON "Parent"("familyId");
