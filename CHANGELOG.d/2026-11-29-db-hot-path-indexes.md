### API — index the hot-path foreign keys the load test found (#1324)
- Migration `0050_hot_path_indexes` adds `Geofence(childId)`, `Device(childId)`, `Child(familyId)` and `Parent(familyId)`. In the 29 Nov 2026 load test (T1, 1,000 families) these lookups ran as full table scans and pinned Postgres at 99% CPU; the Geofence lookup alone took about 60% of database time.
