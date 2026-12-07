### Infrastructure — the cache runs on Valkey 8.1 instead of Redis 7.1 (#1596)
- Staging and production ElastiCache switch engine in place from Redis OSS 7.1 to Valkey 8.1 (same
  protocol, same endpoint, no app change). New parameter group family `valkey8`, still `noeviction`.
- About 20% cheaper per node on the same node type. Staging was switched in place on 7 Dec; the
  `import` block adopts its new parameter group so the next apply does not revert it.
