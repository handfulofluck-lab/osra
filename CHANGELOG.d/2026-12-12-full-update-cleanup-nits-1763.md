### Child Android (Full) — isolate retained-archive and temp-file cleanup passes (#1763 follow-up)

- Separated `pruneRetainedArchivesUpTo` and `pruneOrphanedTempFiles` into independent `runCatching` blocks inside `FullUpdater.cleanupRetainedUpToVersion` so a failure in one pass never skips the other.
- Allowed optional negative `nanoTime` suffixes in `RetainedUpdatePolicy.stageTempPattern` (documenting Android vs JVM clock origins) and added regression coverage for future-dated temp files (clock moved back) and negative-`nanoTime` stale temp files in `FullUpdateBlockedRecovery1704Test`.
