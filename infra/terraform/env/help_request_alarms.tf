# --- "Ask for help" messages: the 30-day clean-up (#2031, ADR-0081) ---------------------------------
# services/api/src/jobs/helpRequestPurge.ts runs on every server each half hour and writes one JSON line per run:
#   {"event":"help_request_purge_failed",...}     alarms on its first occurrence;
#   {"event":"help_request_purge_completed",...}  an hour without one alarms too: no server ran the job.
# Messages expire two hours before their 30 days are over, so both alarms come before any message is too old.
# Missing data counts as breaching there, so a new environment alarms until its first run.
# The lines carry a count or a short error code; no child, family or content.

resource "aws_cloudwatch_log_metric_filter" "help_request_purge" {
  for_each = var.alarms_enabled ? {
    "help-request-purge-failed"    = { event = "help_request_purge_failed", metric = "HelpRequestPurgeFailed" }
    "help-request-purge-completed" = { event = "help_request_purge_completed", metric = "HelpRequestPurgeCompleted" }
  } : {}

  name           = "${local.name_prefix}-${each.key}"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "{ $.event = \"${each.value.event}\" }"

  metric_transformation {
    name          = each.value.metric
    namespace     = "Osra/${local.name_prefix}"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "help_request_purge_failed" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-help-request-purge-failed"
  alarm_description   = "One clean-up of children's Ask for help messages failed (#2031). No message may be kept longer than 30 days. The next run is within 30 minutes: check that it completed, and read the reason on the help_request_purge_failed line."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "HelpRequestPurgeFailed"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-help-request-purge-failed"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.help_request_purge]
}

resource "aws_cloudwatch_metric_alarm" "help_request_purge_missing" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-help-request-purge-missing"
  alarm_description   = "No clean-up of children's Ask for help messages completed for an hour (#2031). No message may be kept longer than 30 days, and the margin is two hours. Check the API's job scheduler and the database."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "HelpRequestPurgeCompleted"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-help-request-purge-missing"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.help_request_purge]
}
