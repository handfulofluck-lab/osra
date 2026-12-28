locals {
  staging_sms_enabled = var.environment == "staging" && var.staging_sms != null
  staging_sms_region  = coalesce(try(var.staging_sms.sms_region, null), var.region)
  # Secrets the execution role must read for the SMS sender: the email mirror and the SMS code HMAC key.
  staging_sms_secret_arns = local.staging_sms_enabled ? compact([
    try(var.staging_sms.email_mirror_secret_arn, null),
    try(var.staging_sms.code_hmac_secret_arn, null),
  ]) : []
}

locals {
  staging_api_task_enabled = local.staging_sms_enabled || local.staging_whatsapp_enabled
  staging_api_account_id   = try(tolist(var.allowed_account_ids)[0], "")
}

# The role belongs to the always-on email/ stack, which made it on 12 Nov 2026 (#584). It is only looked up here: a
# second stack that wants to create it would stop halfway with EntityAlreadyExists. This stack adds its own policies.
data "aws_iam_role" "staging_api_task" {
  count = local.staging_api_task_enabled ? 1 : 0

  name = "osra-staging-api-task"
}

resource "aws_iam_role_policy" "staging_api_sms_and_ses" {
  count = local.staging_sms_enabled ? 1 : 0

  role = data.aws_iam_role.staging_api_task[0].name
  name = "StagingSmsAndEmailMirror"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Simulator in Stockholm, or real sandbox SMS from Frankfurt to verified destination numbers.
        Sid      = "SendStagingSms"
        Effect   = "Allow"
        Action   = ["sms-voice:SendTextMessage"]
        Resource = ["arn:aws:sms-voice:${local.staging_sms_region}:${local.staging_api_account_id}:*"]
        Condition = {
          StringEquals = { "aws:RequestedRegion" = local.staging_sms_region }
        }
      },
      {
        Sid      = "SendStagingSesEmail"
        Effect   = "Allow"
        Action   = ["ses:SendEmail"]
        Resource = ["arn:aws:ses:${var.region}:${local.staging_api_account_id}:identity/*"]
        Condition = {
          StringEquals = { "aws:RequestedRegion" = var.region }
        }
      },
    ]
  })
}

resource "aws_iam_role_policy" "staging_sms_api_execution" {
  count = length(local.staging_sms_secret_arns) > 0 ? 1 : 0

  role = data.terraform_remote_state.base.outputs.execution_role_name
  name = "ReadStagingSmsEmailMirrorSecret"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = local.staging_sms_secret_arns
    }]
  })
}
