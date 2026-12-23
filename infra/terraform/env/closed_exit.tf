# --- Production's only way out (ADR-0077 D1, #637 7988111071) -------------------------------------------
# With closed_exit on, the subnets of the API and the database task have no route to the internet: no NAT, private
# endpoints for AWS, and this small service for the providers outside AWS. It accepts connections from the API's
# tasks only, and opens a tunnel only to the exact hosts below, on port 443 (services/api/src/egress/exit.ts). It
# holds no secret and no AWS permission, and cannot read what passes: TLS runs from the API to the provider.
#
# Adding a host is a reviewed change. A model provider's name never belongs here.

locals {
  # Google Play billing gets its hosts here when production's billing settings exist.
  provider_hosts = concat(
    ["oauth2.googleapis.com", "fcm.googleapis.com"],
    var.apns_enabled ? ["api.push.apple.com"] : [],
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
  description = "Exit service: tunnels asked for by API tasks, outbound HTTPS"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = local.exit_name
  }
}

resource "aws_vpc_security_group_ingress_rule" "exit_from_api" {
  count = var.closed_exit ? 1 : 0

  security_group_id            = aws_security_group.exit[0].id
  description                  = "Tunnels from API tasks only"
  referenced_security_group_id = aws_security_group.api.id
  from_port                    = local.exit_port
  to_port                      = local.exit_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "exit_https" {
  count = var.closed_exit ? 1 : 0

  security_group_id = aws_security_group.exit[0].id
  description       = "HTTPS: providers publish no fixed addresses, so the service itself checks the host"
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

# ECS uses this role to start the container. The container itself gets no role.
resource "aws_iam_role" "exit_execution" {
  count = var.closed_exit ? 1 : 0

  name               = "${local.exit_name}-execution"
  assume_role_policy = local.ai_engine_trust
}

resource "aws_iam_role_policy_attachment" "exit_execution" {
  count = var.closed_exit ? 1 : 0

  role       = aws_iam_role.exit_execution[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_ecs_task_definition" "exit" {
  count = var.closed_exit ? 1 : 0

  family                   = local.exit_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.exit_execution[0].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name                   = "exit"
    image                  = var.api_image
    essential              = true
    command                = ["node", "dist/egress/exit.js"]
    readonlyRootFilesystem = true
    portMappings = [{
      containerPort = local.exit_port
      hostPort      = local.exit_port
      protocol      = "tcp"
    }]
    environment = [
      { name = "NODE_ENV", value = "production" },
      { name = "EXIT_ALLOWED_HOSTS", value = join(",", local.provider_hosts) },
    ]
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
    aws_route_table_association.public,
    aws_vpc_endpoint.ai_engine,
    aws_vpc_security_group_egress_rule.exit_https,
    aws_vpc_security_group_ingress_rule.ai_engine_endpoints,
  ]

  tags = {
    Name = local.exit_name
  }
}

# --- A refused or failed tunnel rings -----------------------------------------------------------------

resource "aws_cloudwatch_log_metric_filter" "exit" {
  for_each = var.closed_exit ? { refused = "ExitRefused", failed = "ExitFailed" } : {}

  name           = "${local.exit_name}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.exit[0].name
  pattern        = "{ $.decision = \"${each.key}\" }"

  metric_transformation {
    name      = each.value
    namespace = "OSRA/${local.name_prefix}"
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "exit" {
  for_each = var.closed_exit ? {
    refused = { threshold = 0, text = "A task asked the exit for a host that is not allowed (env/closed_exit.tf): a missing entry, or code that calls somewhere it must not. The log does not name the host, because the caller chose it." }
    failed  = { threshold = 5, text = "The exit could not reach Google or Apple more than 5 times in 5 minutes. Notifications may not arrive." }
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

# With no exit running nothing is logged, so the two alarms above stay quiet. ECS reports CPU only for running tasks.
resource "aws_cloudwatch_metric_alarm" "exit_down" {
  count = var.closed_exit ? 1 : 0

  alarm_name          = "${local.exit_name}-down"
  alarm_description   = "No exit task has run for 3 minutes. No notification leaves the network. The rest of the app works."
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
