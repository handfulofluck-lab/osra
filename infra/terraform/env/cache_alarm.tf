# --- The API can use its cache ------------------------------------------------------------------------
# services/api/src/jobs/cacheCheck.ts writes one JSON line per API task twice a minute: {"event":"cache_check","down":0}
# or 1. The number becomes the metric, and the highest value counts, so one task without its cache is enough. Three bad
# minutes in a row ring; a short failover does not.
#
# A minute without any line counts as a bad minute (FILL), so the alarm also rings when the lines stop, and an API
# scaled to zero on purpose rings too. FILL is needed for the speed: with a plain metric CloudWatch reaches further
# back for older good values before it uses treat_missing_data, which covers only a metric with no values at all.

resource "aws_cloudwatch_log_metric_filter" "cache_check" {
  count = var.alarms_enabled ? 1 : 0

  name           = "${local.name_prefix}-cache-check"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "{ $.event = \"cache_check\" && $.down = * }"

  # No default_value: a zero for minutes without a line would hide that the lines stopped.
  metric_transformation {
    name      = "CacheDown"
    namespace = "Osra/${local.name_prefix}"
    value     = "$.down"
  }
}

resource "aws_cloudwatch_metric_alarm" "cache_down" {
  count = var.alarms_enabled && var.api_service_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-cache-down"
  alarm_description   = "For 3 minutes an API task could not write to the cache (Valkey), or no task reported on it. If the lines {\"event\":\"cache_check\"} are in the API's log, look at the cache, its security group and its password. If they are missing, look at the API service."
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  metric_query {
    id          = "down"
    expression  = "FILL(reported, 1)"
    label       = "Cache down or not reported"
    return_data = true
  }

  metric_query {
    id = "reported"
    metric {
      namespace   = aws_cloudwatch_log_metric_filter.cache_check[0].metric_transformation[0].namespace
      metric_name = aws_cloudwatch_log_metric_filter.cache_check[0].metric_transformation[0].name
      stat        = "Maximum"
      period      = 60
    }
  }

  tags = {
    Name = "${local.name_prefix}-cache-down"
  }
}
