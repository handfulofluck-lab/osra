# Load-test stack only: run the whole plan INSIDE AWS, so it does not depend on the operator's PC (Karim, 30 Nov
# 2026: day 2 died at the seed step on an STS timeout from the PC's network). Everything is gated on loadtest_mode.
#
#   - a results bucket (emptied into the operator's folder by `loadtest.sh down` before it is destroyed);
#   - the runner: an AWS CLI task that runs loadtest/runner/run-plan.sh (inlined below, like the AI stub), starting the
#     seed task and the k6 generators, waiting for them, and writing logs and CloudWatch numbers to the bucket. Its
#     role may only start, watch and stop tasks of THIS cluster's api and k6 definitions, read this stack's log group,
#     read metrics, and write to this bucket;
#   - the deadline guard: one EventBridge Scheduler run at `loadtest_deadline_utc` that sets the API's autoscaling
#     range and desired count to 0 and stops the database, even if nobody is connected and the runner has died. Its
#     role may do exactly those three calls on this stack's service, scalable target and database. What is left after
#     it fires (NAT, ALB, Valkey, storage) costs cents per hour until `loadtest.sh down` removes everything.

variable "loadtest_deadline_utc" {
  description = "Load-test stack only: when the deadline guard scales everything to zero, as YYYY-MM-DDTHH:MM:SS in UTC. Empty = no guard (loadtest.sh refuses `start` without one)."
  type        = string
  default     = ""

  validation {
    condition     = var.loadtest_deadline_utc == "" || can(regex("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}$", var.loadtest_deadline_utc))
    error_message = "loadtest_deadline_utc must look like 2026-12-01T13:15:00 (UTC, no zone suffix)."
  }
}

variable "loadtest_runner_image" {
  description = "AWS CLI image the runner uses (multi-arch, public ECR). Pin a version; never :latest."
  type        = string
  default     = "public.ecr.aws/aws-cli/aws-cli:2.22.35"
}

locals {
  loadtest_runner_enabled = var.loadtest_mode
  loadtest_guard_enabled  = var.loadtest_mode && var.loadtest_deadline_utc != "" && var.api_service_enabled
  loadtest_log_group_arn  = "arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:log-group:${data.terraform_remote_state.base.outputs.log_group_name}"
  loadtest_task_arn_glob  = "arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:task/${aws_ecs_cluster.main.name}/*"
}

# --- results bucket ---------------------------------------------------------------------------------------------

resource "aws_s3_bucket" "loadtest_results" {
  count = local.loadtest_runner_enabled ? 1 : 0

  bucket = "${local.name_prefix}-results-${data.aws_caller_identity.current.account_id}"
  # Throw-away stack: `down` copies the bucket to the operator's folder first, then it goes with everything else.
  force_destroy = true

  tags = { Name = "${local.name_prefix}-results" }
}

resource "aws_s3_bucket_public_access_block" "loadtest_results" {
  count = local.loadtest_runner_enabled ? 1 : 0

  bucket                  = aws_s3_bucket.loadtest_results[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "loadtest_results" {
  count = local.loadtest_runner_enabled ? 1 : 0

  bucket = aws_s3_bucket.loadtest_results[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# --- the runner ---------------------------------------------------------------------------------------------------

resource "aws_iam_role" "loadtest_runner" {
  count = local.loadtest_runner_enabled ? 1 : 0

  name                 = "${local.name_prefix}-runner"
  assume_role_policy   = local.loadtest_trust["ecs-tasks.amazonaws.com"]
  max_session_duration = 3600

  tags = { Name = "${local.name_prefix}-runner" }
}

locals {
  # Trust for the two roles below: one AWS service, from this account only.
  loadtest_trust = {
    for svc in ["ecs-tasks.amazonaws.com", "scheduler.amazonaws.com"] : svc => jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Action    = "sts:AssumeRole"
        Principal = { Service = svc }
        Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id } }
      }]
    })
  }

  loadtest_task_def_arn = "arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:task-definition"
}

resource "aws_iam_role_policy" "loadtest_runner" {
  count = local.loadtest_runner_enabled ? 1 : 0

  name = "${local.name_prefix}-runner"
  role = aws_iam_role.loadtest_runner[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Only this stack's API (seed, indexes) and k6 definitions, and only on this cluster.
        Sid    = "RunSeedAndGenerators"
        Effect = "Allow"
        Action = "ecs:RunTask"
        Resource = [
          "${local.loadtest_task_def_arn}/${aws_ecs_task_definition.api.family}:*",
          "${local.loadtest_task_def_arn}/${aws_ecs_task_definition.loadtest_k6[0].family}:*",
        ]
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn } }
      },
      {
        Sid      = "WatchAndStopOwnTasks"
        Effect   = "Allow"
        Action   = ["ecs:DescribeTasks", "ecs:StopTask"]
        Resource = local.loadtest_task_arn_glob
      },
      {
        Sid      = "ReadServiceCount"
        Effect   = "Allow"
        Action   = "ecs:DescribeServices"
        Resource = "arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:service/${aws_ecs_cluster.main.name}/*"
      },
      {
        # The tasks it starts run with the stack's execution role (image pull, logs, secrets); nothing else is passed.
        Sid       = "PassExecutionRoleToEcsOnly"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = data.terraform_remote_state.base.outputs.execution_role_arn
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
      {
        Sid      = "ReadOwnLogs"
        Effect   = "Allow"
        Action   = ["logs:FilterLogEvents", "logs:GetLogEvents"]
        Resource = [local.loadtest_log_group_arn, "${local.loadtest_log_group_arn}:*"]
      },
      {
        # GetMetricStatistics cannot be scoped to a resource.
        Sid      = "ReadMetrics"
        Effect   = "Allow"
        Action   = "cloudwatch:GetMetricStatistics"
        Resource = "*"
      },
      {
        # The failover drill (plan step `failover`) and its wait, on this stack's database only.
        Sid      = "FailoverDrill"
        Effect   = "Allow"
        Action   = ["rds:RebootDBInstance", "rds:DescribeDBInstances"]
        Resource = aws_db_instance.main.arn
      },
      {
        Sid      = "WriteResults"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = "${aws_s3_bucket.loadtest_results[0].arn}/*"
      },
    ]
  })
}

resource "aws_ecs_task_definition" "loadtest_runner" {
  count = local.loadtest_runner_enabled ? 1 : 0

  family                   = "${local.name_prefix}-runner"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = data.terraform_remote_state.base.outputs.execution_role_arn
  task_role_arn            = aws_iam_role.loadtest_runner[0].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  # RUN_ID, PLAN and K6_REF come from `loadtest.sh start` as overrides; everything about the stack is fixed here.
  container_definitions = jsonencode([{
    name       = "runner"
    image      = var.loadtest_runner_image
    essential  = true
    entryPoint = ["bash", "-c"]
    command    = [file("${path.module}/../../../loadtest/runner/run-plan.sh")]
    environment = [
      { name = "CLUSTER", value = aws_ecs_cluster.main.name },
      { name = "API_TASKDEF", value = aws_ecs_task_definition.api.arn },
      { name = "K6_TASKDEF", value = aws_ecs_task_definition.loadtest_k6[0].arn },
      { name = "SUBNETS", value = join(",", aws_subnet.private[*].id) },
      { name = "API_SG", value = aws_security_group.api.id },
      { name = "K6_SG", value = aws_security_group.loadtest_k6[0].id },
      { name = "LOG_GROUP", value = data.terraform_remote_state.base.outputs.log_group_name },
      { name = "RESULTS_BUCKET", value = aws_s3_bucket.loadtest_results[0].id },
      { name = "DEADLINE_UTC", value = var.loadtest_deadline_utc },
      { name = "ALB_SUFFIX", value = aws_lb.main.arn_suffix },
      { name = "SERVICE", value = var.api_service_enabled ? aws_ecs_service.api[0].name : "" },
      { name = "RDS_ID", value = aws_db_instance.main.identifier },
      { name = "AWS_DEFAULT_REGION", value = var.region },
      { name = "AWS_PAGER", value = "" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = data.terraform_remote_state.base.outputs.log_group_name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "runner"
      }
    }
  }])

  tags = { Name = "${local.name_prefix}-runner" }
}

# --- the deadline guard -------------------------------------------------------------------------------------------

resource "aws_iam_role" "loadtest_guard" {
  count = local.loadtest_guard_enabled ? 1 : 0

  name                 = "${local.name_prefix}-guard"
  assume_role_policy   = local.loadtest_trust["scheduler.amazonaws.com"]
  max_session_duration = 3600

  tags = { Name = "${local.name_prefix}-guard" }
}

resource "aws_iam_role_policy" "loadtest_guard" {
  count = local.loadtest_guard_enabled ? 1 : 0

  name = "${local.name_prefix}-guard"
  role = aws_iam_role.loadtest_guard[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ScaleApiToZero"
        Effect   = "Allow"
        Action   = ["ecs:UpdateService", "ecs:DescribeServices"]
        Resource = aws_ecs_service.api[0].id
      },
      {
        # Application Auto Scaling has no resource-level permissions for these calls.
        Sid      = "PinAutoscalingAtZero"
        Effect   = "Allow"
        Action   = ["application-autoscaling:RegisterScalableTarget", "application-autoscaling:DescribeScalableTargets", "cloudwatch:DescribeAlarms"]
        Resource = "*"
      },
      {
        Sid      = "StopDatabase"
        Effect   = "Allow"
        Action   = "rds:StopDBInstance"
        Resource = aws_db_instance.main.arn
      },
    ]
  })
}

locals {
  # Universal targets take the API's own request shape: camelCase for ECS, PascalCase for Auto Scaling and RDS.
  loadtest_guard_calls = local.loadtest_guard_enabled ? {
    autoscaling = {
      arn = "arn:aws:scheduler:::aws-sdk:applicationautoscaling:registerScalableTarget"
      input = jsonencode({
        ServiceNamespace  = "ecs"
        ResourceId        = aws_appautoscaling_target.ecs[0].resource_id
        ScalableDimension = "ecs:service:DesiredCount"
        MinCapacity       = 0
        MaxCapacity       = 0
      })
    }
    api = {
      arn   = "arn:aws:scheduler:::aws-sdk:ecs:updateService"
      input = jsonencode({ cluster = aws_ecs_cluster.main.name, service = aws_ecs_service.api[0].name, desiredCount = 0 })
    }
    database = {
      arn   = "arn:aws:scheduler:::aws-sdk:rds:stopDBInstance"
      input = jsonencode({ DbInstanceIdentifier = aws_db_instance.main.identifier })
    }
  } : {}
}

resource "aws_scheduler_schedule" "loadtest_guard" {
  for_each = local.loadtest_guard_calls

  name                         = "${local.name_prefix}-guard-${each.key}"
  schedule_expression          = "at(${var.loadtest_deadline_utc})"
  schedule_expression_timezone = "UTC"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = each.value.arn
    role_arn = aws_iam_role.loadtest_guard[0].arn
    input    = each.value.input

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 10
    }
  }
}

output "loadtest_runner_task_definition_arn" {
  description = "Runner task definition (load-test stack only)."
  value       = local.loadtest_runner_enabled ? aws_ecs_task_definition.loadtest_runner[0].arn : ""
}

output "loadtest_results_bucket" {
  description = "Where the runner writes progress, k6 logs and metrics (load-test stack only)."
  value       = local.loadtest_runner_enabled ? aws_s3_bucket.loadtest_results[0].id : ""
}

output "loadtest_deadline_utc" {
  description = "When the deadline guard scales the stack to zero (load-test stack only)."
  value       = var.loadtest_deadline_utc
}
