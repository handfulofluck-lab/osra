# --- US children under 13 without consent: the message and the deletion (#1372) ---------------------
# services/api/src/jobs/unconfirmedChildDeletion.ts runs on every server each hour and writes one JSON line per run:
#   {"event":"unconfirmed_child_deletion_failed",...}     alarms on its first occurrence;
#   {"event":"unconfirmed_child_deletion_completed",...}  two hours without one alarm too: no server ran the job.
# One variable switches the job and both alarms, so the job never runs without them. While it is off the job does not
# run and there is nothing to miss. Missing data counts as breaching, so switching it on alarms until the first run.
# The lines carry counts and a short error code; no child, family or date.

resource "aws_cloudwatch_log_metric_filter" "unconfirmed_child_deletion" {
  for_each = var.alarms_enabled && var.us_consent_deletion_enabled ? {
    "unconfirmed-child-deletion-failed"    = { event = "unconfirmed_child_deletion_failed", metric = "UnconfirmedChildDeletionFailed" }
    "unconfirmed-child-deletion-completed" = { event = "unconfirmed_child_deletion_completed", metric = "UnconfirmedChildDeletionCompleted" }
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

resource "aws_cloudwatch_metric_alarm" "unconfirmed_child_deletion_failed" {
  count = var.alarms_enabled && var.us_consent_deletion_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-unconfirmed-child-deletion-failed"
  alarm_description   = "One run of the job for US children under 13 without consent failed (#1372). EMAIL_ and NO_OWNER reasons: a parent could not be told, and that child is not deleted until they are. Any other reason: a child may stay longer than the privacy policy says. The next run is within an hour: read the reason on the unconfirmed_child_deletion_failed line."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "UnconfirmedChildDeletionFailed"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-unconfirmed-child-deletion-failed"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.unconfirmed_child_deletion]
}

resource "aws_cloudwatch_metric_alarm" "unconfirmed_child_deletion_missing" {
  count = var.alarms_enabled && var.us_consent_deletion_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-unconfirmed-child-deletion-missing"
  alarm_description   = "No run of the job for US children under 13 without consent completed for two hours (#1372). Parents are not told and children are not deleted after the 30 days of the privacy policy. Check the API's job scheduler (JOBS_ENABLED, US_CONSENT_DELETION_ENABLED), Redis and the database."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "UnconfirmedChildDeletionCompleted"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-unconfirmed-child-deletion-missing"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.unconfirmed_child_deletion]
}
