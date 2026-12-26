# --- The hourly check of our servers (#637, Karim's card of 25 Dec 2026) -------------------------------
# AWS looks after both servers itself, without anybody's sign-in or PC: does each server answer, does its
# database have room, did an update fail, is the month's cost above its budget. One small function in the
# production account, once an hour. It only READS: its role has no action that changes, restarts or deletes
# anything. functions/hourly_check.py says when it sends a mail.
#
# The test server lives in another account, where only a few AWS services may be handed a role
# (org-audit/access.tf), so nothing runs there. That stack only creates a read-only role
# (`hourly_check_reader`) which this one function may use.
#
# A stopped check would look like a healthy server. Two alarms watch the check itself: no run for three
# hours, and a run that ended in an error.

variable "hourly_check" {
  description = "Production only: the hourly read-only check. budgets = production's own budget names; staging = how to read the test server (null leaves it out). Null = no check."
  type = object({
    daily_hour_utc = optional(number, 5) # 09:00 UAE time
    budgets        = optional(list(string), [])
    staging = optional(object({
      account_id = string
      region     = string
      cluster    = string
      services   = list(string)
      database   = string
      budgets    = optional(list(string), [])
    }))
  })
  default = null

  validation {
    condition     = var.hourly_check == null || try(var.hourly_check.daily_hour_utc >= 0 && var.hourly_check.daily_hour_utc <= 23 && floor(var.hourly_check.daily_hour_utc) == var.hourly_check.daily_hour_utc, false)
    error_message = "daily_hour_utc must be a whole hour from 0 to 23."
  }
  validation {
    condition     = try(var.hourly_check.staging, null) == null || try(can(regex("^[0-9]{12}$", var.hourly_check.staging.account_id)), false)
    error_message = "staging.account_id must be a 12-digit account number."
  }
}

variable "hourly_check_reader" {
  description = "Staging only: the read-only role that production's hourly check uses. budgets = the names it may read. Null = no role."
  type = object({
    production_account_id    = string
    permissions_boundary_arn = string
    budgets                  = optional(list(string), [])
  })
  default = null

  validation {
    condition     = var.hourly_check_reader == null || try(can(regex("^[0-9]{12}$", var.hourly_check_reader.production_account_id)), false)
    error_message = "production_account_id must be a 12-digit account number."
  }
}

locals {
  hourly_check_enabled = var.hourly_check != null
  hourly_check_staging = try(var.hourly_check.staging, null)
  hourly_check_name    = "${local.name_prefix}-hourly-check"

  # Fixed names on both sides, so neither stack has to be applied first.
  hourly_check_reader_name = "osra-staging-hourly-check-reader"

  hourly_check_targets = local.hourly_check_enabled ? concat(
    [{
      name       = "live server"
      account_id = data.aws_caller_identity.current.account_id
      region     = var.region
      cluster    = aws_ecs_cluster.main.name
      # Before the server is switched on there is nothing that should answer.
      services = concat(
        var.api_service_enabled ? ["${local.name_prefix}-api"] : [],
        # An AI release without an approval runs no copy on purpose (ai_engine.tf).
        var.api_service_enabled && try(var.ai_engine.approval_sha256, null) != null ? [local.ai_engine_name] : [],
      )
      database              = aws_db_instance.main.identifier
      database_ok           = ["available", "backing-up"]
      database_free_percent = 10
      budgets               = var.hourly_check.budgets
      role_arn              = null
    }],
    local.hourly_check_staging == null ? [] : [{
      name                  = "test server"
      account_id            = local.hourly_check_staging.account_id
      region                = local.hourly_check_staging.region
      cluster               = local.hourly_check_staging.cluster
      services              = local.hourly_check_staging.services
      database              = local.hourly_check_staging.database
      database_ok           = ["available", "backing-up"]
      database_free_percent = 10
      budgets               = local.hourly_check_staging.budgets
      role_arn              = "arn:aws:iam::${local.hourly_check_staging.account_id}:role/${local.hourly_check_reader_name}"
    }],
  ) : []
}

data "archive_file" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  type        = "zip"
  source_file = "${path.module}/functions/hourly_check.py"
  output_path = "${path.module}/.terraform/hourly-check.zip"
}

resource "aws_sns_topic" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  name              = local.hourly_check_name
  kms_master_key_id = try(aws_kms_key.alarms[0].arn, null)

  lifecycle {
    precondition {
      condition     = var.environment == "production" && var.alarms_enabled && var.alarm_email != ""
      error_message = "hourly_check runs in production only, and needs alarms_enabled and alarm_email."
    }
  }
}

# One inbox, not both alarm addresses: this is the daily routine mail.
resource "aws_sns_topic_subscription" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  topic_arn = aws_sns_topic.hourly_check[0].arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

resource "aws_cloudwatch_log_group" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  name              = "/aws/lambda/${local.hourly_check_name}"
  retention_in_days = 90
}

resource "aws_iam_role" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  name = local.hourly_check_name
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  name = "read-and-mail"
  role = aws_iam_role.hourly_check[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      local.hourly_check_read[0],
      [
        {
          Sid      = "OwnLog"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:FilterLogEvents"]
          Resource = ["${aws_cloudwatch_log_group.hourly_check[0].arn}", "${aws_cloudwatch_log_group.hourly_check[0].arn}:*"]
        },
        {
          Sid      = "MailOnly"
          Effect   = "Allow"
          Action   = "sns:Publish"
          Resource = aws_sns_topic.hourly_check[0].arn
        },
        {
          Sid       = "MailTopicKey"
          Effect    = "Allow"
          Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
          Resource  = try(aws_kms_key.alarms[0].arn, "*")
          Condition = { StringEquals = { "kms:ViaService" = "sns.${var.region}.amazonaws.com" } }
        },
      ],
      local.hourly_check_staging == null ? [] : [{
        Sid      = "ReadTheTestServer"
        Effect   = "Allow"
        Action   = "sts:AssumeRole"
        Resource = "arn:aws:iam::${local.hourly_check_staging.account_id}:role/${local.hourly_check_reader_name}"
      }],
    )
  })
}

# The same reading rights on both sides, each limited to its own stack where AWS allows naming a resource.
locals {
  hourly_check_read = [for budgets in local.hourly_check_enabled ? [var.hourly_check.budgets] : var.hourly_check_reader != null ? [var.hourly_check_reader.budgets] : [] : concat(
    [
      {
        Sid       = "ReadServices"
        Effect    = "Allow"
        Action    = ["ecs:ListServices", "ecs:DescribeServices"]
        Resource  = "*"
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn } }
      },
      {
        # These two have no resource-level permission in AWS.
        Sid      = "ReadHealthAndMetrics"
        Effect   = "Allow"
        Action   = ["elasticloadbalancing:DescribeTargetHealth", "cloudwatch:GetMetricStatistics"]
        Resource = "*"
      },
      {
        Sid      = "ReadDatabaseState"
        Effect   = "Allow"
        Action   = "rds:DescribeDBInstances"
        Resource = aws_db_instance.main.arn
      },
    ],
    length(budgets) == 0 ? [] : [{
      Sid      = "ReadBudgets"
      Effect   = "Allow"
      Action   = "budgets:ViewBudget"
      Resource = [for b in budgets : "arn:aws:budgets::${data.aws_caller_identity.current.account_id}:budget/${b}"]
    }],
  )]
}

resource "aws_lambda_function" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  function_name    = local.hourly_check_name
  description      = "Reads both servers once an hour and mails when something is wrong. Changes nothing."
  role             = aws_iam_role.hourly_check[0].arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "hourly_check.handler"
  filename         = data.archive_file.hourly_check[0].output_path
  source_code_hash = data.archive_file.hourly_check[0].output_base64sha256
  timeout          = 300 # a problem is looked at twice, 90 seconds apart
  memory_size      = 256

  environment {
    variables = {
      TOPIC_ARN      = aws_sns_topic.hourly_check[0].arn
      CHECK_SETTINGS = jsonencode({ daily_hour_utc = var.hourly_check.daily_hour_utc, targets = local.hourly_check_targets })
    }
  }

  depends_on = [aws_iam_role_policy.hourly_check, aws_cloudwatch_log_group.hourly_check]
}

resource "aws_cloudwatch_event_rule" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  name                = local.hourly_check_name
  description         = "Seven minutes past every hour"
  schedule_expression = "cron(7 * * * ? *)"
}

resource "aws_lambda_permission" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  statement_id   = "OnlyTheHourlyRule"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.hourly_check[0].function_name
  principal      = "events.amazonaws.com"
  source_arn     = aws_cloudwatch_event_rule.hourly_check[0].arn
  source_account = data.aws_caller_identity.current.account_id
}

resource "aws_cloudwatch_event_target" "hourly_check" {
  count = local.hourly_check_enabled ? 1 : 0

  rule = aws_cloudwatch_event_rule.hourly_check[0].name
  arn  = aws_lambda_function.hourly_check[0].arn

  depends_on = [aws_lambda_permission.hourly_check]
}

# The check's own watch. Both go to the two alarm addresses, not through the check's topic.
resource "aws_cloudwatch_metric_alarm" "hourly_check" {
  for_each = local.hourly_check_enabled ? {
    stopped = { metric = "Invocations", operator = "LessThanThreshold", periods = 3, missing = "breaching", text = "The hourly server check has not run for three hours. Nobody is watching the servers until it runs again." }
    failed  = { metric = "Errors", operator = "GreaterThanOrEqualToThreshold", periods = 1, missing = "notBreaching", text = "The hourly server check ended in an error, so its mail may be missing." }
  } : {}

  alarm_name          = "${local.hourly_check_name}-${each.key}"
  alarm_description   = each.value.text
  namespace           = "AWS/Lambda"
  metric_name         = each.value.metric
  dimensions          = { FunctionName = aws_lambda_function.hourly_check[0].function_name }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = each.value.periods
  threshold           = 1
  comparison_operator = each.value.operator
  treat_missing_data  = each.value.missing
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# --- Staging's half: a role that can only read, for that one function --------------------------------------
resource "aws_iam_role" "hourly_check_reader" {
  count = var.hourly_check_reader != null ? 1 : 0

  name                 = local.hourly_check_reader_name
  description          = "Read-only, for production's hourly server check"
  permissions_boundary = var.hourly_check_reader.permissions_boundary_arn
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${var.hourly_check_reader.production_account_id}:root" }
      Action    = "sts:AssumeRole"
      # Naming the role as principal would need it to exist first; this admits the same one role.
      Condition = { ArnEquals = { "aws:PrincipalArn" = "arn:aws:iam::${var.hourly_check_reader.production_account_id}:role/${var.project}-production-hourly-check" } }
    }]
  })

  lifecycle {
    precondition {
      condition     = var.environment == "staging"
      error_message = "hourly_check_reader belongs to staging only."
    }
  }
}

resource "aws_iam_role_policy" "hourly_check_reader" {
  count = var.hourly_check_reader != null ? 1 : 0

  name   = "read-only"
  role   = aws_iam_role.hourly_check_reader[0].id
  policy = jsonencode({ Version = "2012-10-17", Statement = local.hourly_check_read[0] })
}
