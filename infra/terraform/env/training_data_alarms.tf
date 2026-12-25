# --- AI training sets: the 30-day deletion and withdrawals (#1373, ADR-0050) ------------------------
# services/api/src/jobs/trainingDataExpiry.ts runs on every server each half hour and writes one JSON line per run:
#   {"event":"training_data_expiry_failed",...}     alarms on its first occurrence;
#   {"event":"training_data_expiry_completed",...}  an hour without one alarms too: no server ran the job, or a set
#                                                   lies where no running server or task can reach it ("..._waiting").
# A set is deleted a day before its 30 days are over, so both alarms come before any set is too old.
# Missing data counts as breaching there, so a new environment alarms until its first run.
# The lines carry counts or a short error code; no family, path or content.

resource "aws_cloudwatch_log_metric_filter" "training_data" {
  for_each = var.alarms_enabled ? {
    "training-data-expiry-failed"    = { event = "training_data_expiry_failed", metric = "TrainingDataExpiryFailed" }
    "training-data-expiry-completed" = { event = "training_data_expiry_completed", metric = "TrainingDataExpiryCompleted" }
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

resource "aws_cloudwatch_metric_alarm" "training_data_failed" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-training-data-expiry-failed"
  alarm_description   = "One clean-up of the AI training sets failed (#1373). A set must be gone within 30 days, and a family that withdraws must leave it. The next run is within 30 minutes: check that it completed, and read the counts on the training_data_expiry_failed line."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "TrainingDataExpiryFailed"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-training-data-expiry-failed"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.training_data]
}

resource "aws_cloudwatch_metric_alarm" "training_data_missing" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-training-data-expiry-missing"
  alarm_description   = "No clean-up of the AI training sets completed for an hour (#1373). Look for training_data_expiry_waiting lines: then a set lies where the API can't reach it, and the task that holds it didn't run. Otherwise check the API's job scheduler and the database."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "TrainingDataExpiryCompleted"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-training-data-expiry-missing"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.training_data]
}
