# --- Alarms from the 29 Nov - 1 Dec 2026 load test --------------------------------------------------
# The failures the load test found never showed up as errors in the existing alarms (alarms.tf): after a
# 94 s RDS failover every API task answered each request in 10 s for 21 minutes, with zero 5xx, and at
# 50,000 families requests queued to the 60 s ALB timeout. These alarms watch the symptoms that did show:
# slow answers, traffic falling away, the API pinned at its task ceiling, the database failing over, and
# Prisma's pool-timeout line in the API's logs. RDS CPU (80% for 15 min) is already in alarms.tf. Every
# threshold is a starting point, to be tuned from the first weeks of traffic.

locals {
  load_test_alarms = var.alarms_enabled
  # The service alarms need the API service; the task-ceiling alarm also needs Container Insights.
  load_test_service_alarms = var.alarms_enabled && var.api_service_enabled
}

# p95 answer time above 2 s for 3 minutes. Healthy p95 in the load test was 0.3 s; the failover and the
# saturation both pushed it to 10-59 s while 5xx stayed near zero.
resource "aws_cloudwatch_metric_alarm" "alb_latency_p95" {
  count = local.load_test_alarms ? 1 : 0

  alarm_name          = "${local.name_prefix}-alb-latency-p95"
  alarm_description   = "API p95 answer time above 2 s for 3 minutes (healthy is about 0.3 s). Seen in the 1 Dec 2026 load test during a database failover (dead connection pools) and at saturation. Check /health/deep, RDS events and the API task count."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 3
  threshold           = 2
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  # With waiting questions (#2354, command_wait.tf) only the ordinary group counts: a wait is no slow answer.
  dimensions = merge(
    { LoadBalancer = aws_lb.main.arn_suffix },
    local.command_wait_enabled ? { TargetGroup = aws_lb_target_group.api.arn_suffix } : {},
  )
  alarm_actions = local.alarm_actions
  ok_actions    = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-alb-latency-p95"
  }
}

# Requests fall well below what this hour usually brings (CloudWatch anomaly band, learnt per time of day).
# During the failover requests fell from about 74,000 to 27,000 a minute with no errors anywhere.
resource "aws_cloudwatch_metric_alarm" "alb_traffic_drop" {
  count = local.load_test_alarms ? 1 : 0

  alarm_name          = "${local.name_prefix}-alb-traffic-drop"
  alarm_description   = "API requests below the expected band for this time of day for 15 minutes: apps may be failing before they reach us, or the API is stalling. Seen in the 1 Dec 2026 load test after a database failover."
  evaluation_periods  = 3
  comparison_operator = "LessThanLowerThreshold"
  threshold_metric_id = "band"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  metric_query {
    id          = "requests"
    return_data = true
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      stat        = "Sum"
      period      = 300
      dimensions  = { LoadBalancer = aws_lb.main.arn_suffix }
    }
  }

  metric_query {
    id          = "band"
    expression  = "ANOMALY_DETECTION_BAND(requests, 3)"
    label       = "Expected requests"
    return_data = true
  }

  tags = {
    Name = "${local.name_prefix}-alb-traffic-drop"
  }
}

# The API has run at its task ceiling for 10 minutes: autoscaling cannot add capacity, so requests queue
# (or, with load shedding, are refused with 503). The 50,000-family steps sat at 30/30 tasks throughout.
resource "aws_cloudwatch_metric_alarm" "api_at_max_tasks" {
  count = local.load_test_service_alarms && var.container_insights ? 1 : 0

  alarm_name          = "${local.name_prefix}-api-at-max-tasks"
  alarm_description   = "API at its maximum task count (api_max_count) for 10 minutes: autoscaling has no room left. Raise api_max_count (and the Fargate vCPU quota) or reduce load."
  namespace           = "ECS/ContainerInsights"
  metric_name         = "RunningTaskCount"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.api_max_count
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { ClusterName = aws_ecs_cluster.main.name, ServiceName = aws_ecs_service.api[0].name }
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-api-at-max-tasks"
  }
}

# Prisma's pool-timeout line (P2024) in the API's logs, more than 10 a minute for 2 minutes. On 29 Nov one
# task logged 253,897 of these in 52 minutes while it served 20% of all requests as failures.
resource "aws_cloudwatch_log_metric_filter" "prisma_pool_timeout" {
  count = local.load_test_alarms ? 1 : 0

  name           = "${local.name_prefix}-prisma-pool-timeout"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "\"Timed out fetching a new connection from the connection pool\""

  metric_transformation {
    name          = "PrismaPoolTimeouts"
    namespace     = "Osra/${local.name_prefix}"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "prisma_pool_timeout" {
  count = local.load_test_alarms ? 1 : 0

  alarm_name          = "${local.name_prefix}-prisma-pool-timeouts"
  alarm_description   = "More than 10 Prisma pool timeouts (P2024) a minute for 2 minutes: a task's database pool is exhausted or dead (after a failover), or the database is saturated. See the RDS failover runbook."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "PrismaPoolTimeouts"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-prisma-pool-timeouts"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.prisma_pool_timeout]
}

# Any RDS failover, reboot or availability event on this environment's database reaches the alarm topic
# at once, so the on-call checks that the API recovered (the runbook's first step).
resource "aws_cloudwatch_event_rule" "rds_failover" {
  count = local.load_test_alarms ? 1 : 0

  name        = "${local.name_prefix}-rds-failover"
  description = "RDS failover, reboot or availability events on ${aws_db_instance.main.identifier}"
  event_pattern = jsonencode({
    source        = ["aws.rds"]
    "detail-type" = ["RDS DB Instance Event"]
    resources     = [aws_db_instance.main.arn]
    detail = {
      # Matches when the event's category list holds either value (reboots are "availability").
      EventCategories = ["failover", "availability"]
    }
  })
}

resource "aws_cloudwatch_event_target" "rds_failover" {
  count = local.load_test_alarms ? 1 : 0

  rule      = aws_cloudwatch_event_rule.rds_failover[0].name
  target_id = "alarm-topic"
  arn       = aws_sns_topic.alarms[0].arn
}
