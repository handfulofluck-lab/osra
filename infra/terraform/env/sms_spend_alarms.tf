# --- SMS spend warnings (#2027) -------------------------------------------------------------------
# The API estimates what its texts cost and writes one JSON line when the month's total passes $25, $50
# or $75 (sign-in texts stop at $75; only SOS texts continue, to $100):
#   {"event":"sms_spend_threshold","thresholdUsd":25,"month":"2026-12"}
# Each line mails the environment's alarm topic. It carries no phone number and no family.

resource "aws_cloudwatch_log_metric_filter" "sms_spend" {
  count = var.alarms_enabled ? 1 : 0

  name           = "${local.name_prefix}-sms-spend-threshold"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "{ $.event = \"sms_spend_threshold\" }"

  metric_transformation {
    name          = "SmsSpendThreshold"
    namespace     = "Osra/${local.name_prefix}"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "sms_spend" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-sms-spend-threshold"
  alarm_description   = "This month's texts passed $25, $50 or $75 of the $100 limit (#2027). The log line says which. At $75 sign-in texts stop; at $100 SOS texts stop."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "SmsSpendThreshold"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-sms-spend-threshold"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.sms_spend]
}

# The $100 is used up and an SOS text was refused, for the first time this month. Parents still get the app
# alert and the email, but no texts until next month:
#   {"event":"sms_sos_refused","limitUsd":100,"month":"2026-12"}

resource "aws_cloudwatch_log_metric_filter" "sms_sos_refused" {
  count = var.alarms_enabled ? 1 : 0

  name           = "${local.name_prefix}-sms-sos-refused"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "{ $.event = \"sms_sos_refused\" }"

  metric_transformation {
    name          = "SmsSosRefused"
    namespace     = "Osra/${local.name_prefix}"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "sms_sos_refused" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-sms-sos-refused"
  alarm_description   = "ACT NOW: the $100 for texts is used up and an SOS text was refused (#2027). No SOS texts go out until next month. The app alert and the email still do. Raising the limit needs Karim's yes."
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = "SmsSosRefused"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-sms-sos-refused"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.sms_sos_refused]
}
