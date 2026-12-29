# IAM is not per-session: recreating roles on every `up` churns policy propagation and can make a
# fresh task fail to read its secrets for a few seconds. The role only names resources base owns.

data "aws_iam_policy_document" "ecs_tasks_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# Pulls the image and writes container logs; the inline policy below adds the four API secrets.
resource "aws_iam_role" "execution" {
  name                 = "${local.name_prefix}-ecs-execution"
  permissions_boundary = var.permissions_boundary_arn
  assume_role_policy   = data.aws_iam_policy_document.ecs_tasks_assume_role.json

  tags = {
    Name = "${local.name_prefix}-ecs-execution"
  }
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_secrets" {
  statement {
    sid     = "ReadApiSecrets"
    actions = ["secretsmanager:GetSecretValue"]
    resources = concat([
      aws_secretsmanager_secret.database_url.arn,
      aws_secretsmanager_secret.jwt_secret.arn,
      aws_secretsmanager_secret.vault_key.arn,
      # Unconditional: read access to a container that holds no value grants nothing, and the task needs
      # this the moment push_enabled maps it. Without it ECS fails at start with
      # ResourceInitializationError (AccessDenied on the secret) (#318 review).
      aws_secretsmanager_secret.fcm_service_account.arn,
      # Same reasoning for the APNs key and apns_enabled (#695).
      aws_secretsmanager_secret.apns_key_p8.arn,
      ], aws_secretsmanager_secret.demo_password[*].arn, aws_secretsmanager_secret.internal_hmac_secret[*].arn,
    aws_secretsmanager_secret.redis_url[*].arn)
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  name   = "${local.name_prefix}-read-api-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_secrets.json
}
