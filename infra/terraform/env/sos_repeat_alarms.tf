# --- Missed SOS repeats (#2027) --------------------------------------------------------------------
# A repeat of an SOS (app alert, email or text) could not be sent within 10 minutes of its due time, so a
# parent missed it. The first alert is not affected, and the next repeat is still tried:
#   {"event":"sos_repeat_missed","channel":"app","dueMinute":75}
# The line carries no family, child or alert id.

resource "aws_cloudwatch_log_metric_filter" "sos_repeat_missed" {
  count = var.alarms_enabled ? 1 : 0

  name           = "${local.name_prefix}-sos-repeat-missed"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "{ $.event = \"sos_repeat_missed\" }"

  metric_transformation {
    name          = "SosRepeatMissed"
    namespace     = "Osra/${local.name_prefix}"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "sos_repeat_missed" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-sos-repeat-missed"
  alarm_description   = "A parent missed a repeat of an open SOS (#2027). The log line says which channel and which minute. Check the API's database and Redis connections."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "SosRepeatMissed"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-sos-repeat-missed"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.sos_repeat_missed]
}
