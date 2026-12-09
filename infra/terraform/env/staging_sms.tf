locals {
  staging_sms_enabled = var.environment == "staging" && var.staging_sms != null
  staging_sms_account = try(tolist(var.allowed_account_ids)[0], "")
}

resource "aws_iam_role" "staging_api_task" {
  count = local.staging_sms_enabled ? 1 : 0

  name = "${local.name_prefix}-api-task"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.staging_sms_account }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.region}:${local.staging_sms_account}:*" }
      }
    }]
  })

  tags = {
    Name = "${local.name_prefix}-api-task"
  }
}

resource "aws_iam_role_policy" "staging_api_sms_and_ses" {
  count = local.staging_sms_enabled ? 1 : 0

  role = aws_iam_role.staging_api_task[0].id
  name = "StagingSmsAndEmailMirror"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "SendStagingSimulatorSms"
        Effect   = "Allow"
        Action   = ["sms-voice:SendTextMessage"]
        Resource = ["arn:aws:sms-voice:${var.region}:${local.staging_sms_account}:*"]
        Condition = {
          StringEquals = { "aws:RequestedRegion" = var.region }
        }
      },
      {
        Sid      = "SendStagingSesEmail"
        Effect   = "Allow"
        Action   = ["ses:SendEmail"]
        Resource = ["arn:aws:ses:${var.region}:${local.staging_sms_account}:identity/*"]
        Condition = {
          StringEquals = { "aws:RequestedRegion" = var.region }
        }
      },
    ]
  })
}

resource "aws_iam_role_policy" "staging_sms_api_execution" {
  count = local.staging_sms_enabled ? 1 : 0

  role = data.terraform_remote_state.base.outputs.execution_role_name
  name = "ReadStagingSmsEmailMirrorSecret"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = [var.staging_sms.email_mirror_secret_arn]
    }]
  })
}
