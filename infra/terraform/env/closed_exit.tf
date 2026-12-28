# --- Production's only way out (ADR-0077 D1, #637 7988111071) -------------------------------------------
# With closed_exit on, the subnets of the API and the database task have no route to the internet: no NAT, private
# endpoints for AWS, and this small service, which sends the push messages and checks Google Play purchases itself
# (services/api/src/egress/sender.ts). It accepts connections from the API's tasks only, and only a few named operations.
# It holds the two push keys, so the API holds none, and it has no AWS permission of its own.
#
# These are the names it needs. Adding one is a reviewed change. A model provider's name never belongs here.

locals {
  provider_hosts = concat(
    var.push_enabled ? ["oauth2.googleapis.com", "fcm.googleapis.com"] : [],
    var.apns_enabled ? ["api.push.apple.com"] : [],
    # Google Play payments (#685): two for the sign-in, one for purchases, one for Google's public keys. Apple needs none.
    var.play_billing == null ? [] : ["sts.googleapis.com", "iamcredentials.googleapis.com", "androidpublisher.googleapis.com", "www.googleapis.com"],
  )

  # The push settings go to whichever service sends: the exit when it is on, otherwise the API (ecs.tf).
  # Staging keeps the key, its id and the team id in one JSON value (apns_secret_json), so there the ids are secrets too.
  apns_key_arn = data.terraform_remote_state.base.outputs.apns_key_p8_secret_arn
  apns_env = concat(
    var.apns_enabled && !var.apns_secret_json ? [
      { name = "APNS_KEY_ID", value = var.apns_key_id },
      { name = "APNS_TEAM_ID", value = var.apns_team_id },
    ] : [],
    var.apns_enabled ? [
      { name = "APNS_BUNDLE_ID", value = var.apns_bundle_id },
      { name = "APNS_DEVICE_BUNDLE_ID", value = var.apns_device_bundle_id },
      { name = "APNS_ENV", value = var.apns_env },
    ] : [],
  )
  push_secrets = concat(
    var.push_enabled ? [
      { name = "FCM_SERVICE_ACCOUNT_JSON", valueFrom = data.terraform_remote_state.base.outputs.fcm_service_account_secret_arn },
    ] : [],
    var.apns_enabled && !var.apns_secret_json ? [{ name = "APNS_KEY_P8", valueFrom = local.apns_key_arn }] : [],
    var.apns_enabled && var.apns_secret_json ? [
      { name = "APNS_KEY_P8", valueFrom = "${local.apns_key_arn}:p8::" },
      { name = "APNS_KEY_ID", valueFrom = "${local.apns_key_arn}:keyId::" },
      { name = "APNS_TEAM_ID", valueFrom = "${local.apns_key_arn}:teamId::" },
    ] : [],
  )

  exit_name = "${local.name_prefix}-exit"
  exit_host = "exit.${local.name_prefix}.internal"
  exit_port = 3128
}

# No route block, so nothing but the VPC itself. The S3 endpoint (ai_engine.tf) adds its own.
resource "aws_route_table" "closed" {
  count  = var.closed_exit ? 1 : 0
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-private-closed"
  }
}

resource "aws_security_group" "exit" {
  count = var.closed_exit ? 1 : 0

  name        = local.exit_name
  description = "Exit service: requests from API tasks, outbound HTTPS"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = local.exit_name
  }
}

resource "aws_vpc_security_group_ingress_rule" "exit_from_api" {
  count = var.closed_exit ? 1 : 0

  security_group_id            = aws_security_group.exit[0].id
  description                  = "Requests from API tasks only"
  referenced_security_group_id = aws_security_group.api.id
  from_port                    = local.exit_port
  to_port                      = local.exit_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "exit_https" {
  count = var.closed_exit ? 1 : 0

  security_group_id = aws_security_group.exit[0].id
  description       = "HTTPS: Google and Apple publish no fixed addresses. The program calls their push and payment services only"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "api_to_exit" {
  count = var.closed_exit ? 1 : 0

  security_group_id            = aws_security_group.api.id
  description                  = "Exit service"
  referenced_security_group_id = aws_security_group.exit[0].id
  from_port                    = local.exit_port
  to_port                      = local.exit_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "api_to_s3" {
  count = var.closed_exit ? 1 : 0

  security_group_id = aws_security_group.api.id
  description       = "Image layers through the S3 gateway endpoint, whose policy names the buckets"
  prefix_list_id    = one(aws_vpc_endpoint.ai_engine_s3[*].prefix_list_id)
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_service_discovery_service" "exit" {
  count = var.closed_exit ? 1 : 0
  name  = "exit"

  dns_config {
    namespace_id   = one(aws_service_discovery_private_dns_namespace.ai_engine[*].id)
    routing_policy = "MULTIVALUE"

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  health_check_custom_config {}

  # AWS does not return the empty block (see ai_engine.tf).
  lifecycle {
    ignore_changes = [health_check_custom_config]
  }
}

resource "aws_cloudwatch_log_group" "exit" {
  count = var.closed_exit ? 1 : 0

  name              = "/ecs/${local.exit_name}"
  retention_in_days = local.audit_retention
}

# ECS uses this role to start the container.
resource "aws_iam_role" "exit_execution" {
  count = var.closed_exit ? 1 : 0

  name                 = "${local.exit_name}-execution"
  permissions_boundary = var.permissions_boundary_arn
  assume_role_policy   = local.ai_engine_trust
}

resource "aws_iam_role_policy_attachment" "exit_execution" {
  count = var.closed_exit ? 1 : 0

  role       = aws_iam_role.exit_execution[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# To start the container, ECS reads the two push keys and no other secret.
resource "aws_iam_role_policy" "exit_push_keys" {
  count = var.closed_exit ? 1 : 0

  name = "${local.exit_name}-push-keys"
  role = aws_iam_role.exit_execution[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "ReadPushKeys"
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [for s in local.push_secrets : s.valueFrom]
    }]
  })
}

# The container's own role, only with Play payments: a name that Google recognises, with no AWS permission at all.
# Google must trust this role and not the API's, or a taken-over API could sign in to Google by itself.
resource "aws_iam_role" "exit_task" {
  count = var.closed_exit && var.play_billing != null ? 1 : 0

  name                 = local.exit_name
  permissions_boundary = var.permissions_boundary_arn
  assume_role_policy   = local.ai_engine_trust
}

resource "aws_ecs_task_definition" "exit" {
  count = var.closed_exit ? 1 : 0

  family                   = local.exit_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.exit_execution[0].arn
  task_role_arn            = one(aws_iam_role.exit_task[*].arn)

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name                   = "exit"
    image                  = var.api_image
    essential              = true
    command                = ["node", "dist/egress/sender.js"]
    readonlyRootFilesystem = true
    portMappings = [{
      containerPort = local.exit_port
      hostPort      = local.exit_port
      protocol      = "tcp"
    }]
    environment = concat([{ name = "NODE_ENV", value = "production" }], local.apns_env, local.play_client_env)
    secrets     = local.push_secrets
    healthCheck = {
      command     = ["CMD", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1:${local.exit_port}/health"]
      interval    = 10
      timeout     = 3
      retries     = 3
      startPeriod = 10
    }
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.exit[0].name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "exit"
      }
    }
    stopTimeout = 30
  }])

  tags = {
    Name = local.exit_name
  }
}

# Two tasks, one per zone, so losing one does not stop notifications.
resource "aws_ecs_service" "exit" {
  count = var.closed_exit ? 1 : 0

  name                  = local.exit_name
  cluster               = aws_ecs_cluster.main.id
  task_definition       = aws_ecs_task_definition.exit[0].arn
  desired_count         = 2
  launch_type           = "FARGATE"
  platform_version      = "1.4.0"
  wait_for_steady_state = true

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # A public address is how a task reaches the internet without a NAT. The security group lets nobody in but the API.
  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.exit[0].id]
    assign_public_ip = true
  }

  service_registries {
    registry_arn = aws_service_discovery_service.exit[0].arn
  }

  depends_on = [
    aws_iam_role_policy_attachment.exit_execution,
    aws_iam_role_policy.exit_push_keys,
    aws_route_table_association.public,
    aws_vpc_endpoint.ai_engine,
    aws_vpc_security_group_egress_rule.exit_https,
    aws_vpc_security_group_ingress_rule.ai_engine_endpoints,
  ]

  tags = {
    Name = local.exit_name
  }
}

# --- A refused or failed push rings -------------------------------------------------------------------

resource "aws_cloudwatch_log_metric_filter" "exit" {
  # A dead token also counts as failed in the log, but it is normal: the family removed the app.
  for_each = var.closed_exit ? {
    refused = { metric = "ExitRefused", pattern = "{ $.decision = \"refused\" }" }
    failed  = { metric = "ExitFailed", pattern = "{ $.event = \"push\" && $.decision = \"failed\" && $.reason = \"provider\" }" }
    # A purchase that Google does not know is an answer, not a failure: its reason is "rejected".
    billing = { metric = "ExitBillingFailed", pattern = "{ $.event = \"billing\" && $.decision = \"failed\" && $.reason = \"provider\" }" }
    # Everything that left the network, delivered or not: a made-up token reaches Google or Apple as well.
    volume = { metric = "PushesOut", pattern = "{ $.event = \"push\" && $.decision != \"refused\" }" }
  } : {}

  name           = "${local.exit_name}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.exit[0].name
  pattern        = each.value.pattern

  metric_transformation {
    name      = each.value.metric
    namespace = "OSRA/${local.name_prefix}"
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "exit" {
  for_each = var.closed_exit ? {
    refused = { threshold = 0, text = "A task asked the exit for something OSRA does not do: a new message that is not in lib/push/messages.ts, a setting, or code that must not run. The log line gives the reason." }
    failed  = { threshold = 5, text = "Google or Apple did not accept more than 5 pushes in 5 minutes. Notifications may not arrive." }
    billing = { threshold = 0, text = "Google did not answer a question about a Play purchase. New purchases may not switch the plan on, and Google refunds a purchase that is not confirmed within 3 days. The API's log gives the reason." }
  } : {}

  alarm_name          = "${local.exit_name}-${each.key}"
  alarm_description   = each.value.text
  namespace           = aws_cloudwatch_log_metric_filter.exit[each.key].metric_transformation[0].namespace
  metric_name         = aws_cloudwatch_log_metric_filter.exit[each.key].metric_transformation[0].name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# A taken-over API could send valid pushes to many phones, or many to one, and use the token or the delivery id to pass
# out small pieces of data. Nothing is held back here: a cap could silence an SOS, and limits are Karim's decision.
# The numbers fit the closed beta. Raise them in a reviewed change when real traffic comes near.
resource "aws_cloudwatch_metric_alarm" "exit_volume" {
  for_each = var.closed_exit ? {
    burst = { period = 300, threshold = 100, text = "5 minutes" }
    hour  = { period = 3600, threshold = 400, text = "an hour" }
  } : {}

  alarm_name          = "${local.exit_name}-volume-${each.key}"
  alarm_description   = "More than ${each.value.threshold} pushes left in ${each.value.text}, more than the closed beta should need. Compare with the API's own push lines: if they do not match, treat the API as taken over."
  namespace           = aws_cloudwatch_log_metric_filter.exit["volume"].metric_transformation[0].namespace
  metric_name         = aws_cloudwatch_log_metric_filter.exit["volume"].metric_transformation[0].name
  statistic           = "Sum"
  period              = each.value.period
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# With no exit running nothing is logged, so the two alarms above stay quiet. ECS reports CPU only for running tasks.
resource "aws_cloudwatch_metric_alarm" "exit_down" {
  count = var.closed_exit ? 1 : 0

  alarm_name          = "${local.exit_name}-down"
  alarm_description   = "No exit task has run for 3 minutes. No notification leaves the network and no Play purchase can be checked. The rest of the app works."
  namespace           = "AWS/ECS"
  metric_name         = "CPUUtilization"
  dimensions          = { ClusterName = aws_ecs_cluster.main.name, ServiceName = aws_ecs_service.exit[0].name }
  statistic           = "SampleCount"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# --- A direct attempt to leave rings ------------------------------------------------------------------
# The exit never sees a task that tries the internet directly. The network refuses it, and this log records it, for a
# listed name's address and a raw address alike. A name that is not listed is refused earlier, by the DNS filter, which
# has its own log and alarm (dns_allow_list.tf). A record holds addresses and ports, no content.

resource "aws_cloudwatch_log_group" "blocked" {
  count = var.closed_exit ? 1 : 0

  name              = "/vpc/${local.name_prefix}-blocked"
  retention_in_days = local.audit_retention
}

resource "aws_iam_role" "blocked_log" {
  count = var.closed_exit ? 1 : 0

  name                 = "${local.name_prefix}-blocked-log"
  permissions_boundary = var.permissions_boundary_arn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Condition = { StringEquals = { "aws:SourceAccount" = local.ai_engine_account } }
    }]
  })
}

resource "aws_iam_role_policy" "blocked_log" {
  count = var.closed_exit ? 1 : 0

  name = "write"
  role = aws_iam_role.blocked_log[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
      Resource = "${aws_cloudwatch_log_group.blocked[0].arn}:*"
    }]
  })
}

# The API's subnets and the AI service's: neither has a reason to call an address outside.
resource "aws_flow_log" "blocked" {
  for_each = var.closed_exit ? {
    api-0 = aws_subnet.private[0].id
    api-1 = aws_subnet.private[1].id
    ai-0  = aws_subnet.ai_engine[0].id
    ai-1  = aws_subnet.ai_engine[1].id
  } : {}

  subnet_id                = each.value
  traffic_type             = "REJECT"
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.blocked[0].arn
  iam_role_arn             = aws_iam_role.blocked_log[0].arn
  max_aggregation_interval = 60
  log_format               = "$${srcaddr} $${dstaddr} $${dstport} $${protocol} $${action} $${flow-direction} $${interface-id} $${start}"

  tags = {
    Name = "${local.name_prefix}-blocked-${each.key}"
  }

  depends_on = [aws_iam_role_policy.blocked_log]
}

resource "aws_cloudwatch_log_metric_filter" "blocked" {
  count = var.closed_exit ? 1 : 0

  name           = "${local.name_prefix}-direct-attempt"
  log_group_name = aws_cloudwatch_log_group.blocked[0].name
  # 10.20.* is this VPC (network.tf). Checked with AWS's own filter test (README).
  pattern = "[src, dst != \"10.20.*\", port, protocol, action = \"REJECT\", direction = \"egress\", interface, start]"

  metric_transformation {
    name      = "DirectAttempts"
    namespace = "OSRA/${local.name_prefix}"
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "blocked" {
  count = var.closed_exit ? 1 : 0

  alarm_name          = "${local.name_prefix}-direct-attempt"
  alarm_description   = "A task in the API's or the AI service's subnets tried to reach an address outside the network and was refused. Log: ${aws_cloudwatch_log_group.blocked[0].name}."
  namespace           = aws_cloudwatch_log_metric_filter.blocked[0].metric_transformation[0].namespace
  metric_name         = aws_cloudwatch_log_metric_filter.blocked[0].metric_transformation[0].name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}
