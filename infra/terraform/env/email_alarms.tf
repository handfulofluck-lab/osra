# --- Unusually many e-mails, and an SOS e-mail that did not go out (#637, #2027) ------------------------
# The API may mail any address (base/email.tf limits the sender, not the receiver or the text), so a taken-over API
# could carry data out by mail, past the closed exit. Nothing is held back here: a cap could silence an SOS, and
# limits are Karim's decision. SES counts the e-mails itself, so the API cannot hide them.
#
# The numbers fit a small start: sign-up, sign-in and SOS mail only, summaries are opt-in. Staging sent at most 3 a
# day in December 2026. An SES sandbox account stops at 200 a day, so the day alarm stays below that. Raise the
# numbers in a reviewed change when real traffic comes near.
resource "aws_cloudwatch_metric_alarm" "email_volume" {
  for_each = var.alarms_enabled && local.production_api_task_role_arn != null ? {
    hour = { period = 3600, threshold = 50, text = "an hour" }
    day  = { period = 86400, threshold = 150, text = "a day" }
  } : {}

  alarm_name          = "${local.name_prefix}-email-volume-${each.key}"
  alarm_description   = "More than ${each.value.threshold} e-mails left in ${each.value.text}, more than a small start should need. Compare with new accounts, summaries and SOS in the same time. If they do not explain it, treat the API as taken over."
  namespace           = "AWS/SES"
  metric_name         = "Send"
  statistic           = "Sum"
  period              = each.value.period
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-email-volume-${each.key}"
  }
}

# The API writes one line per SOS and per later e-mail or text of it (`lib/sosDelivery.ts`):
#   [sos] out-of-band outcome eligible=2 emailSent=1 emailUnconfigured=0 emailFailed=1 smsAccepted=...
# It carries only numbers. Each pattern rings on the first occurrence, for the first e-mail and for a repeat.
locals {
  sos_email_problems = var.alarms_enabled ? {
    "sos-email-refused" = {
      metric      = "SosEmailRefused"
      pattern     = "\"[sos] out-of-band outcome\" -\"emailFailed=0\""
      description = "ACT NOW: the e-mail provider refused at least one SOS e-mail (#2027). A parent may not have got it. The app alert is separate. Check SES in this region: sending paused, quota used up, or the address refused."
    }
    "sos-email-not-set-up" = {
      metric      = "SosEmailNotSetUp"
      pattern     = "\"[sos] out-of-band outcome\" -\"emailUnconfigured=0\""
      description = "ACT NOW: an SOS e-mail was not sent, because this server has no e-mail provider (#2027). Check EMAIL_PROVIDER and EMAIL_FROM."
    }
    "sos-email-dispatch-failed" = {
      metric      = "SosEmailDispatchFailed"
      pattern     = "\"[sos] out-of-band dispatch failed\""
      description = "ACT NOW: the e-mails and texts of an SOS stopped before they were sent (#2027). The app alert is separate. Check the API's database connection."
    }
  } : {}
}

resource "aws_cloudwatch_log_metric_filter" "sos_email" {
  for_each = local.sos_email_problems

  name           = "${local.name_prefix}-${each.key}"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = each.value.pattern

  metric_transformation {
    name          = each.value.metric
    namespace     = "Osra/${local.name_prefix}"
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "sos_email" {
  for_each = local.sos_email_problems

  alarm_name          = "${local.name_prefix}-${each.key}"
  alarm_description   = each.value.description
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = each.value.metric
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-${each.key}"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.sos_email]
}
