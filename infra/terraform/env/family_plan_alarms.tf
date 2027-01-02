# --- Family plan warnings (#811) ------------------------------------------------------------------
# The API writes one JSON line to stdout when a family's purchase is ignored for entitlement:
#   {"event":"family_plan_recovery_ceiling",...}  a grace/on-hold purchase passed the lost-push ceiling,
#                                                 so the store's renewal push probably never reached us;
#   {"event":"family_plan_missing_expiry",...}    a purchase row has no expiry date (a data bug).
#   {"event":"billing.refund_unanswered",...}    Google Play has not said for a day which month a refund was for.
# The first two mean a paying family may have lost access. Each becomes a metric and an alarm that mails
# the environment's alarm topic on the first occurrence. The lines carry only the family id and a hash of
# the store reference, never a receipt; the refund line carries only a count.

locals {
  family_plan_events = var.alarms_enabled ? {
    "family-plan-recovery-ceiling" = {
      event       = "family_plan_recovery_ceiling"
      metric      = "FamilyPlanRecoveryCeiling"
      description = "A family's store purchase passed the grace/on-hold recovery ceiling and was dropped from entitlement (#811). Check the store's server notifications for that family."
    }
    "family-plan-missing-expiry" = {
      event       = "family_plan_missing_expiry"
      metric      = "FamilyPlanMissingExpiry"
      description = "A family purchase row has no expiry date and was ignored for entitlement (#811). A data bug: fix the row."
    }
    # Written once an hour while it lasts, so two hours keep it one alarm instead of one mail an hour.
    "refund-unanswered" = {
      event       = "billing.refund_unanswered"
      metric      = "RefundUnanswered"
      period      = 7200
      description = "A Google refund has had no answer from Play for 24 hours, so the plan is still on (osra-security#230). Check the server's access to Google Play."
    }
    # The next five are written by each run of the pause job, every 10 minutes while they last.
    "service-pause-stopped" = {
      event       = "service_pause.stopped"
      metric      = "ServicePauseStopped"
      period      = 1800
      description = "Unusually many families were about to lose protection for a failed payment, so no more are paused (#2024). Find out why, then release the job with service-pause-cli.js --release."
    }
    "service-pause-not-confirmed" = {
      event       = "service_pause.not_confirmed"
      metric      = "ServicePauseNotConfirmed"
      period      = 1800
      description = "The store did not confirm a failed payment at the moment of the pause, so protection stays on (#2024). Check the server's access to the store."
    }
    "service-pause-not-warned" = {
      event       = "service_pause.not_warned"
      metric      = "ServicePauseNotWarned"
      period      = 1800
      description = "A parent could not be warned by e-mail, so that family is not paused (#2024). Check the e-mail service. If the address refuses, ask the family owner to correct it: docs/ops/runbook-service-pause.md."
    }
    "service-pause-trial-not-plausible" = {
      event       = "service_pause.trial_not_plausible"
      metric      = "ServicePauseTrialNotPlausible"
      period      = 1800
      description = "A free trial has no start, no end or lasts less than promised, so that family is neither warned nor paused (#2484). A data bug: docs/ops/runbook-service-pause.md."
    }
    "service-pause-trials-unexplained" = {
      event       = "service_pause.trials_unexplained"
      metric      = "ServicePauseTrialsUnexplained"
      period      = 1800
      description = "More free trials were paused within 24 hours than began that long ago (#2484). Nothing is stopped. Find out why: docs/ops/runbook-service-pause.md."
    }
  } : {}
}

resource "aws_cloudwatch_log_metric_filter" "family_plan" {
  for_each = local.family_plan_events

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

resource "aws_cloudwatch_metric_alarm" "family_plan" {
  for_each = local.family_plan_events

  alarm_name          = "${local.name_prefix}-${each.key}"
  alarm_description   = each.value.description
  namespace           = "Osra/${local.name_prefix}"
  metric_name         = each.value.metric
  statistic           = "Sum"
  period              = try(each.value.period, 300)
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-${each.key}"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.family_plan]
}
