# --- AI scoring alarm (9 Dec 2026) -----------------------------------------------------------------
# On 9 Dec the staging AI engine refused every call for ~5 hours (missing model pins) and the API quietly
# fell back to keyword rules: nothing alarmed. The API now logs one warn line per scan the AI was expected
# to score but did not (`AI_FALLBACK_LOG_MSG` in services/api/src/routes/social.ts). This counts those
# lines and alarms on the existing per-environment topic. Karim approved (decision card, 9 Dec 20:07 UAE).

resource "aws_cloudwatch_log_metric_filter" "ai_scan_fallback" {
  count = var.alarms_enabled ? 1 : 0

  name           = "${local.name_prefix}-ai-scan-fallback"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "{ $.aiFallback IS TRUE }"

  metric_transformation {
    name          = "AiScanFallbackToRules"
    namespace     = "OSRA/${local.name_prefix}"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "ai_scan_fallback" {
  count = var.alarms_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-ai-scan-fallback"
  alarm_description   = "Chat scans fell back to keyword rules (AI gave no verdict) 3+ times in 5 minutes. Check the AI engine logs."
  namespace           = "OSRA/${local.name_prefix}"
  metric_name         = "AiScanFallbackToRules"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 3
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-ai-scan-fallback"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.ai_scan_fallback]
}
