# --- Nightly deletion job (#1377, legal pack Schedule 5.3) ------------------------------------------
# services/api/src/jobs/usageRollup.ts writes one JSON line per run:
#   {"event":"retention_run_failed",...}     a category could not be deleted; the next hourly tick retries it;
#   {"event":"retention_run_completed",...}  every category was processed.
# The failed line alarms on its first occurrence. The second alarm covers a run that wrote nothing at all (no
# instance awake at the hour, Redis down, scheduler off): 27 hours without a completed run. The job runs
# once a day and its hourly tick can drift by up to an hour between days, so 27 leaves room for one retry.
# Missing data counts as breaching there, so a new environment alarms until its first nightly run.
# The lines carry the day, counts, category names and short error codes; no child, family or content.

resource "aws_cloudwatch_log_metric_filter" "retention" {
  for_each = var.alarms_enabled ? {
    "retention-run-failed"    = { event = "retention_run_failed", metric = "RetentionRunFailed" }
    "retention-run-completed" = { event = "retention_run_completed", metric = "RetentionRunCompleted" }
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

resource "aws_cloudwatch_metric_alarm" "retention_failed" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-retention-run-failed"
  alarm_description   = "The nightly deletion job could not delete at least one category (#1377). Read the retention_run_failed line for the category; it retries hourly."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "RetentionRunFailed"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-retention-run-failed"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.retention]
}

resource "aws_cloudwatch_metric_alarm" "retention_missing" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-retention-run-missing"
  alarm_description   = "No nightly deletion run has completed for 27 hours (#1377). Expired family data may still be stored. Check the API's job scheduler and Redis."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "RetentionRunCompleted"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 27
  datapoints_to_alarm = 27
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-retention-run-missing"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.retention]
}
