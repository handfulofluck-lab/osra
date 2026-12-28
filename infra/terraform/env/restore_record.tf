# --- The restore record: settings and alarms (base/restore_record.tf holds the bucket) ---------------
# The bucket's name is on the DNS list (dns_allow_list.tf), and the private way to S3 allows it (ai_engine.tf).

locals {
  restore_record_bucket = var.restore_record_enabled ? try(data.terraform_remote_state.base.outputs.restore_record_bucket, "") : ""

  restore_record_env = concat(
    var.restore_record_enabled ? [{ name = "RESTORE_RECORD_BUCKET", value = local.restore_record_bucket }] : [],
    var.restore_id != "" ? [{ name = "RESTORE_ID", value = var.restore_id }] : [],
  )

  restore_record_problems = var.alarms_enabled && var.restore_record_enabled ? {
    "restore-record-late" = {
      metric      = "RestoreRecordLate"
      pattern     = "restore_record_late"
      description = "For more than 5 minutes the API could not copy deletions and withdrawals out of the database. They wait there and nothing is lost, but a restore now could bring them back. A crashed task is still replaced as long as another one has run in the last 10 minutes. Check the restore-record bucket."
    }
    # Every message about a closed API or a broken record holds these two words (services/api/src/lib/restoreRecord.ts).
    "restore-record-closed" = {
      metric      = "RestoreRecordClosed"
      pattern     = "\"restore record:\""
      description = "ACT NOW: the database and the restore record do not fit together, or a file of the record is missing or damaged. API tasks may refuse to run; the log line says which. After a restore that is right until the replay has finished. Otherwise a copy of the database may have written to the same bucket (README, The restore record)."
    }
  } : {}
}

resource "aws_cloudwatch_log_metric_filter" "restore_record" {
  for_each = local.restore_record_problems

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

resource "aws_cloudwatch_metric_alarm" "restore_record" {
  for_each = local.restore_record_problems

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
  ok_actions          = local.alarm_actions

  tags = {
    Name = "${local.name_prefix}-${each.key}"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.restore_record]
}
