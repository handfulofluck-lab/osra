# --- Production's private AI service: OSRA's own models only (ADR-0077, #1963) ----------------------
# It reads children's messages, so it can reach nothing but what it needs to start: its subnets have no
# route to the internet. The image, its logs and the model archives come through VPC endpoints. Its role
# reads released archives and holds no other permission, and only the API's tasks can call it.
#
# To change the served release, apply twice: first add the new serving configuration to
# accepted_config_sha256 and roll the API, then change the engine (ADR-0077 D2). Going back is the reverse.

locals {
  ai_engine_enabled = var.ai_engine != null
  ai_engine_name    = "${local.name_prefix}-ai-engine"
  ai_engine_account = try(tolist(var.allowed_account_ids)[0], "")
  ai_engine_port    = 8000

  ai_engine_bucket_arn = local.ai_engine_enabled ? "arn:aws:s3:::${data.terraform_remote_state.base.outputs.ai_release_bucket}" : ""

  ai_engine_api_env = local.ai_engine_enabled ? [
    { name = "AI_ENGINE_URL", value = "http://ai.${local.name_prefix}.internal:${local.ai_engine_port}" },
    { name = "OSRA_AI_ACCEPTED_CONFIG_SHA256", value = join(",", var.ai_engine.accepted_config_sha256) },
  ] : []

  ai_engine_trust = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.ai_engine_account }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.region}:${local.ai_engine_account}:*" }
      }
    }]
  })
}

# --- Network: no internet route --------------------------------------------------------------------

resource "aws_subnet" "ai_engine" {
  count = local.ai_engine_enabled ? 2 : 0

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index + 30)
  availability_zone = local.azs[count.index]

  tags = {
    Name = "${local.ai_engine_name}-${count.index + 1}"
  }
}

# Local routes only. The S3 endpoint below adds its own.
resource "aws_route_table" "ai_engine" {
  count  = local.ai_engine_enabled ? 1 : 0
  vpc_id = aws_vpc.main.id

  tags = {
    Name = local.ai_engine_name
  }
}

resource "aws_route_table_association" "ai_engine" {
  count = local.ai_engine_enabled ? 2 : 0

  subnet_id      = aws_subnet.ai_engine[count.index].id
  route_table_id = aws_route_table.ai_engine[0].id
}

resource "aws_vpc_endpoint" "ai_engine_s3" {
  count = local.ai_engine_enabled ? 1 : 0

  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = concat([aws_route_table.ai_engine[0].id], aws_route_table.closed[*].id)

  # ECR serves image layers from this AWS-owned bucket.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([{
      Sid       = "ReadReleasesAndImageLayers"
      Effect    = "Allow"
      Principal = "*"
      Action    = ["s3:GetObject"]
      Resource  = ["${local.ai_engine_bucket_arn}/own-model/*", "arn:aws:s3:::prod-${var.region}-starport-layer-bucket/*"]
      }], var.restore_record_enabled ? [{
      # Behind the closed exit the API comes this way too. Who may do it is decided by its role and the bucket's policy.
      Sid       = "RestoreRecord"
      Effect    = "Allow"
      Principal = "*"
      Action    = ["s3:GetObject", "s3:PutObject", "s3:ListBucket"]
      Resource  = ["arn:aws:s3:::${local.restore_record_bucket}", "arn:aws:s3:::${local.restore_record_bucket}/restore-record/*"]
    }] : [])
  })

  tags = {
    Name = "${local.ai_engine_name}-s3"
  }
}

# Private DNS makes the whole VPC use these, the API included, so they sit in both zones and accept the VPC.
resource "aws_vpc_endpoint" "ai_engine" {
  # Without a NAT, the API also needs its secrets and its mail service here.
  for_each = local.ai_engine_enabled ? toset(concat(["ecr.api", "ecr.dkr", "logs"], var.closed_exit ? ["secretsmanager", "email"] : [])) : toset([])

  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = aws_subnet.ai_engine[*].id
  security_group_ids  = [aws_security_group.ai_engine_endpoints[0].id]

  # Our own account's identities only. Otherwise a stolen task could send data to someone else's account through AWS.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "OwnAccountOnly"
      Effect    = "Allow"
      Principal = "*"
      Action    = "*"
      Resource  = "*"
      Condition = { StringEquals = { "aws:PrincipalAccount" = local.ai_engine_account } }
    }]
  })

  tags = {
    Name = "${local.ai_engine_name}-${each.key}"
  }
}

resource "aws_security_group" "ai_engine_endpoints" {
  count = local.ai_engine_enabled ? 1 : 0

  name        = "${local.ai_engine_name}-endpoints"
  description = "Private addresses of ECR and CloudWatch Logs"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.ai_engine_name}-endpoints"
  }
}

resource "aws_vpc_security_group_ingress_rule" "ai_engine_endpoints" {
  count = local.ai_engine_enabled ? 1 : 0

  security_group_id = aws_security_group.ai_engine_endpoints[0].id
  description       = "HTTPS from inside the VPC"
  cidr_ipv4         = aws_vpc.main.cidr_block
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_security_group" "ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0

  name        = local.ai_engine_name
  description = "AI service: requests from API tasks, outbound to the private AWS endpoints only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = local.ai_engine_name
  }
}

resource "aws_vpc_security_group_ingress_rule" "ai_engine_from_api" {
  count = local.ai_engine_enabled ? 1 : 0

  security_group_id            = aws_security_group.ai_engine[0].id
  description                  = "Scoring requests from API tasks only"
  referenced_security_group_id = aws_security_group.api.id
  from_port                    = local.ai_engine_port
  to_port                      = local.ai_engine_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "api_to_ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0

  security_group_id            = aws_security_group.api.id
  description                  = "AI service"
  referenced_security_group_id = aws_security_group.ai_engine[0].id
  from_port                    = local.ai_engine_port
  to_port                      = local.ai_engine_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "ai_engine_to_endpoints" {
  count = local.ai_engine_enabled ? 1 : 0

  security_group_id            = aws_security_group.ai_engine[0].id
  description                  = "ECR and CloudWatch Logs through their private endpoints"
  referenced_security_group_id = aws_security_group.ai_engine_endpoints[0].id
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "ai_engine_to_s3" {
  count = local.ai_engine_enabled ? 1 : 0

  security_group_id = aws_security_group.ai_engine[0].id
  description       = "S3 through the gateway endpoint, whose policy names the two buckets"
  prefix_list_id    = aws_vpc_endpoint.ai_engine_s3[0].prefix_list_id
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

# --- Address --------------------------------------------------------------------------------------

resource "aws_service_discovery_private_dns_namespace" "ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0
  name  = "${local.name_prefix}.internal"
  vpc   = aws_vpc.main.id
}

resource "aws_service_discovery_service" "ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0
  name  = "ai"

  dns_config {
    namespace_id   = aws_service_discovery_private_dns_namespace.ai_engine[0].id
    routing_policy = "MULTIVALUE"

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  # ECS reports the health here, so an engine that is not ready normally leaves DNS. When no task is ready, Route 53 may
  # still return their addresses. What protects a message is the engine itself: it answers 503 until it is ready.
  health_check_custom_config {}

  # AWS does not return the empty block, so without this every plan forces a replacement (#962, 23 Nov).
  lifecycle {
    ignore_changes = [health_check_custom_config]
  }
}

# --- Roles ----------------------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0

  name              = "/ecs/${local.ai_engine_name}"
  retention_in_days = 90
}

resource "aws_iam_role" "ai_engine_task" {
  count = local.ai_engine_enabled ? 1 : 0

  name                 = "${local.ai_engine_name}-task"
  permissions_boundary = var.permissions_boundary_arn
  assume_role_policy   = local.ai_engine_trust
}

resource "aws_iam_role_policy" "ai_engine_task" {
  count = local.ai_engine_enabled ? 1 : 0

  role = aws_iam_role.ai_engine_task[0].id
  name = "ReadReleasedModels"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = ["${local.ai_engine_bucket_arn}/own-model/*"]
    }]
  })
}

resource "aws_iam_role" "ai_engine_execution" {
  count = local.ai_engine_enabled ? 1 : 0

  name                 = "${local.ai_engine_name}-execution"
  permissions_boundary = var.permissions_boundary_arn
  assume_role_policy   = local.ai_engine_trust
}

resource "aws_iam_role_policy" "ai_engine_execution" {
  count = local.ai_engine_enabled ? 1 : 0

  role = aws_iam_role.ai_engine_execution[0].id
  name = "PullAndLog"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = ["*"]
      },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = ["arn:aws:ecr:${var.region}:${local.ai_engine_account}:repository/${local.name_prefix}/ai-engine"]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["${trimsuffix(aws_cloudwatch_log_group.ai_engine[0].arn, ":*")}:log-stream:*"]
      },
    ]
  })
}

# --- Task and service -----------------------------------------------------------------------------

resource "aws_ecs_task_definition" "ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0

  family                   = local.ai_engine_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  # The size staging runs the same models on.
  cpu                = 2048
  memory             = 8192
  execution_role_arn = aws_iam_role.ai_engine_execution[0].arn
  task_role_arn      = aws_iam_role.ai_engine_task[0].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "ai-engine"
    image     = "${data.terraform_remote_state.base.outputs.ai_engine_repository_url}@${var.ai_engine.image_digest}"
    essential = true
    portMappings = [{
      containerPort = local.ai_engine_port
      hostPort      = local.ai_engine_port
      protocol      = "tcp"
    }]
    environment = concat([
      { name = "OSRA_DEPLOYMENT_SCOPE", value = "production" },
      { name = "OSRA_AI_RELEASE", value = var.ai_engine.release },
      { name = "OSRA_AI_RELEASE_SHA256", value = var.ai_engine.release_sha256 },
      { name = "OSRA_AI_RELEASE_BUCKET", value = data.terraform_remote_state.base.outputs.ai_release_bucket },
      ], var.ai_engine.approval_sha256 == "" ? [] : [
      { name = "OSRA_AI_APPROVAL_SHA256", value = var.ai_engine.approval_sha256 },
    ])
    # Healthy means every released language passed its controls on the real models (ADR-0077 D3).
    healthCheck = {
      command     = ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://localhost:${local.ai_engine_port}/health/ready', timeout=4).close()"]
      interval    = 30
      timeout     = 5
      retries     = 5
      startPeriod = 300
    }
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ai_engine[0].name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "ai-engine"
      }
    }
  }])

  tags = {
    Name = local.ai_engine_name
  }
}

resource "aws_ecs_service" "ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0

  name            = local.ai_engine_name
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.ai_engine[0].arn
  # Without an approval the engine refuses to serve, so only the one-off proof task runs.
  desired_count         = var.ai_engine.approval_sha256 == "" ? 0 : var.ai_engine.tasks
  launch_type           = "FARGATE"
  platform_version      = "1.4.0"
  wait_for_steady_state = true

  # The old release keeps answering until the new one has proved itself.
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = aws_subnet.ai_engine[*].id
    security_groups  = [aws_security_group.ai_engine[0].id]
    assign_public_ip = false
  }

  service_registries {
    registry_arn = aws_service_discovery_service.ai_engine[0].arn
  }

  depends_on = [
    aws_iam_role_policy.ai_engine_execution,
    aws_iam_role_policy.ai_engine_task,
    aws_route_table_association.ai_engine,
    aws_vpc_endpoint.ai_engine,
    aws_vpc_endpoint.ai_engine_s3,
    aws_vpc_security_group_egress_rule.ai_engine_to_endpoints,
    aws_vpc_security_group_egress_rule.ai_engine_to_s3,
    aws_vpc_security_group_ingress_rule.ai_engine_endpoints,
  ]

  tags = {
    Name = local.ai_engine_name
  }
}
