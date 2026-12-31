resource "aws_elasticache_subnet_group" "main" {
  name       = "${local.name_prefix}-redis"
  subnet_ids = aws_subnet.private[*].id

  tags = {
    Name = "${local.name_prefix}-redis"
  }
}

# Valkey 8 parameter-group family (switched from redis7 on 2026-12-07; see the note on the replication group below).
#
# `maxmemory-policy = noeviction` is a security setting, not a tuning knob (ADR-0032). The default
# `allkeys-lru` lets the cache silently delete the keys that carry revocation state —
# `auth:session-version:<parentId>`, `revoked:token:<jti>`, `revoked:device:<deviceId>` — under memory
# pressure, and an evicted key reads as "nothing was revoked". Since the API now stores every
# revocation in Postgres and treats these keys as a cache, an eviction costs a database read rather
# than a resurrection; noeviction turns a full node into write errors the API fails closed on instead
# of a silent data loss whose only symptom is a revoked session that works again.
resource "aws_elasticache_parameter_group" "cache" {
  name        = "${local.name_prefix}-valkey"
  family      = "valkey8"
  description = "OSRA ${var.environment} Valkey defaults"

  parameter {
    name  = "maxmemory-policy"
    value = "noeviction"
  }

  tags = {
    Name = "${local.name_prefix}-valkey"
  }

  # The new group must exist before the replication group moves onto it and the old redis7 group is deleted.
  lifecycle {
    create_before_destroy = true
  }
}

# No import block on purpose (Codex review on #1596): staging was switched in place through the API on
# 2026-12-07 with a hand-made group `osra-staging-valkey8`. This group has a different name, so the next
# staging apply simply creates it, moves the cluster onto it (the engine is already valkey 8.1, so no engine
# change) and deletes the old redis7 group; a fresh up.sh after down.sh takes the plain create path. The
# hand-made group is deleted by hand once staging is on this one. Production gets the in-place engine change.

# Staging: one node, no replica. Production (#714): a primary and a replica in the other AZ with
# automatic failover, and TLS in transit. ADR-0028 names ElastiCache Valkey because the API fail-closes parent
# sessions when Redis is unreachable; a second node would double the bill for a cache whose bulk is
# rebuildable — the revocation keys are rebuilt from Postgres, not from another node (ADR-0032).
# Staging accepts the restart risk.
#
# Engine is Valkey 8.1 (2026-12-07, Karim: "switch all to valkey"). Valkey is the Linux Foundation fork of
# Redis OSS 7.2: same protocol and commands, so the API's ioredis client, pub/sub fan-out (psubscribe) and the
# revocation keys work unchanged. ElastiCache prices Valkey nodes about 20% below Redis OSS (Frankfurt,
# 7 Dec 2026: cache.t4g.medium US$0.0576 vs US$0.072 an hour; cache.m7g.large US$0.1504 vs US$0.188), and
# Valkey avoids Redis OSS extended-support fees. The engine change is in place (no replacement, endpoint
# unchanged); going back to Redis OSS would need a new replication group. Earlier history: on 2026-10-22 the
# Valkey engine list failed in me-central-1, so staging started on redis 7.1; eu-north-1 and eu-central-1 both
# list valkey 7.2-9.1.
resource "aws_elasticache_replication_group" "main" {
  replication_group_id = "${local.name_prefix}-redis"
  description          = "OSRA ${var.environment} cache for fan-out and revocation flags"
  engine               = "valkey"
  engine_version       = "8.1"
  node_type            = var.redis_node_type
  num_cache_clusters   = var.redis_num_nodes
  parameter_group_name = aws_elasticache_parameter_group.cache.name
  subnet_group_name    = aws_elasticache_subnet_group.main.name
  security_group_ids   = [aws_security_group.redis.id]
  port                 = 6379

  # A single node cannot have automatic failover or Multi-AZ (the variable's validation enforces it).
  automatic_failover_enabled = var.redis_failover
  multi_az_enabled           = var.redis_failover

  # With TLS on, ecs.tf hands the API a rediss:// URL; ioredis turns TLS on for that scheme by itself
  # (test: services/api/test/redis-url-tls.test.ts). Changing this replaces the group (#714).
  transit_encryption_enabled = var.redis_transit_encryption
  at_rest_encryption_enabled = true

  apply_immediately          = var.environment != "production"
  auto_minor_version_upgrade = true

  # One daily snapshot (ADR-0032). The rest of the keyspace is reconstructible — pub/sub fan-out,
  # usage counters, refresh records — but the revocation keys are not: `auth:session-version:<parentId>`
  # (a monotonic counter, whose loss reads as "nothing was revoked"), `revoked:token:<jti>` (the
  # single-logout record, mirrored in the RevokedToken table) and `revoked:device:<deviceId>` (what
  # makes an unpaired phone's 10-year token answer 401). Postgres is the record for all three and the
  # API rebuilds each key on a miss, so the snapshot is a second line of defence, not the mechanism:
  # it bounds the window in which a restart plus a missing Postgres row could resurrect a session.
  snapshot_retention_limit = 1

  tags = {
    Name = "${local.name_prefix}-redis"
  }

  # Production's AUTH token is set by production-secrets.sh (modify-replication-group --auth-token), so the
  # token never enters state (#766 item 3). Terraform must not try to undo it.
  lifecycle {
    ignore_changes = [auth_token, auth_token_update_strategy]
  }
}

# The rate limiter keeps its counters here under `rl:` (each expires with its one-minute window), so
# a flood from many addresses grows the keyspace. Under `noeviction` a full node turns writes into
# errors, revocation writes included, so warn well before that. One alarm per node, because either may
# be the primary after a failover. Staging has no alerting topic, so its alarm shows only in the
# console; production sends it to the SNS topic in alarms.tf.
resource "aws_cloudwatch_metric_alarm" "redis_memory" {
  count = var.redis_num_nodes

  alarm_name          = count.index == 0 ? "${local.name_prefix}-redis-memory-70" : "${local.name_prefix}-redis-memory-70-${format("%03d", count.index + 1)}"
  alarm_description   = "Cache (Valkey) memory above 70% (noeviction: a full node refuses writes, revocations included)."
  namespace           = "AWS/ElastiCache"
  metric_name         = "DatabaseMemoryUsagePercentage"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 70
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  dimensions = {
    CacheClusterId = "${aws_elasticache_replication_group.main.replication_group_id}-${format("%03d", count.index + 1)}"
  }

  tags = {
    Name = count.index == 0 ? "${local.name_prefix}-redis-memory-70" : "${local.name_prefix}-redis-memory-70-${format("%03d", count.index + 1)}"
  }
}

moved {
  from = aws_cloudwatch_metric_alarm.redis_memory
  to   = aws_cloudwatch_metric_alarm.redis_memory[0]
}

# A burstable node (cache.t…) uses its whole processor only while it has CPU credits. At zero it falls to its base
# share (10% on cache.t4g.micro) and every API request waits for it: in the drill of 29 Dec 2026 throughput halved
# while the database and the API stood half idle (osra#1501). A full cache.t4g.micro holds 288 credits and earns
# 12 an hour. A new or replaced node starts near zero, so this alarm is on for its first hours.
resource "aws_cloudwatch_metric_alarm" "redis_cpu_credits" {
  count = startswith(var.redis_node_type, "cache.t") ? var.redis_num_nodes : 0

  alarm_name          = "${local.name_prefix}-redis-cpu-credits-low-${format("%03d", count.index + 1)}"
  alarm_description   = "Cache (Valkey) node has under 30 CPU credits left. At zero every request slows down: find the load, or take a larger node. Expected for some hours after a node is new."
  namespace           = "AWS/ElastiCache"
  metric_name         = "CPUCreditBalance"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 3
  threshold           = 30
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  dimensions = {
    CacheClusterId = "${aws_elasticache_replication_group.main.replication_group_id}-${format("%03d", count.index + 1)}"
  }

  tags = {
    Name = "${local.name_prefix}-redis-cpu-credits-low-${format("%03d", count.index + 1)}"
  }
}
