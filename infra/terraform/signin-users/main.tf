# --- The two 90-day sign-in users (Karim's request, 25 Dec 2026; conditions: osra-security#201) -------------
# osra-claude-production  Claude's administrator user in the production account
# osra-codex-mcp          Codex's administrator user in the management account (staging); no role in production
#
# Both sign in through AWS Sign-In (OAuth, AWS MCP server) with a password and an authenticator app, never with
# an access key. Karim sets the password and the authenticator in the console, so neither is in this code, the
# state or a chat. The sign-in duration (90 days) belongs to the password and is set outside Terraform too.
#
# Changing a policy on one of these users ends its sign-in session (AWS revokes the refresh tokens), and Karim
# then has to sign in again: a plan that touches aws_iam_user_policy* here needs that said beforehand.
#
# osra-claude-mcp (management account, since 5 Dec 2026) is only watched here, not managed: a later change to
# its policies would end the session that runs until 25 March 2027.
#
# A separate root with its own state, so it can be applied without the unapplied Mac changes in org-audit/.
# Reviewed plan with its hash and Karim's go, like every change that reaches the production account.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    encrypt      = true
    use_lockfile = true
  }
}

variable "region" {
  description = "Home region of the organisation trail and its alarms."
  type        = string
  default     = "eu-central-1"
}

variable "management_account_id" {
  description = "The organisation's management account."
  type        = string
}

variable "production_account_id" {
  description = "The production account."
  type        = string
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.management_account_id]
}

provider "aws" {
  alias               = "production"
  region              = var.region
  allowed_account_ids = [var.production_account_id]

  assume_role {
    role_arn     = "arn:aws:iam::${var.production_account_id}:role/OrganizationAccountAccessRole"
    session_name = "terraform-signin-users"
  }
}

locals {
  production_user     = "osra-claude-production"
  codex_user          = "osra-codex-mcp"
  production_user_arn = "arn:aws:iam::${var.production_account_id}:user/${local.production_user}"
  karim_sso_roles     = "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*"

  require_mfa = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "NothingWithoutSecondFactor"
      Effect    = "Deny"
      Action    = "*"
      Resource  = "*"
      Condition = { BoolIfExists = { "aws:MultiFactorAuthPresent" = "false" } }
    }]
  })
}

# --- Users ------------------------------------------------------------------------------------------------

resource "aws_iam_user" "production" {
  provider = aws.production
  name     = local.production_user
  tags     = { project = "osra", purpose = "claude-90-day-signin" }
}

resource "aws_iam_user_policy_attachment" "production_admin" {
  provider   = aws.production
  user       = aws_iam_user.production.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

resource "aws_iam_user_policy" "production_require_mfa" {
  provider = aws.production
  name     = "osra-require-mfa"
  user     = aws_iam_user.production.name
  policy   = local.require_mfa
}

resource "aws_iam_user" "codex" {
  name = local.codex_user
  tags = { project = "osra", purpose = "codex-90-day-signin" }
}

resource "aws_iam_user_policy_attachment" "codex_admin" {
  user       = aws_iam_user.codex.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

resource "aws_iam_user_policy" "codex_require_mfa" {
  name   = "osra-require-mfa"
  user   = aws_iam_user.codex.name
  policy = local.require_mfa
}

# Hangs on the user, so an administrator could remove it: it states the scope, and alarms.tf reports a change.
resource "aws_iam_user_policy" "codex_no_live_account" {
  name = "osra-no-live-account"
  user = aws_iam_user.codex.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "NoRolesInTheLiveAccount"
      Effect = "Deny"
      Action = ["sts:AssumeRole", "sts:AssumeRoot"]
      Resource = [
        "arn:aws:iam::${var.production_account_id}:role/*",
        "arn:aws:iam::${var.production_account_id}:root",
      ]
    }]
  })
}

# --- The production user cannot lift its own limits ---------------------------------------------------------
# Account-wide in production, so it holds even if the policy on the user is gone. Karim's Identity Center roles
# are the only way to change it. Attaching a policy stays allowed on purpose: whoever has to stop the user can
# attach AWSDenyAll at once, and an attached policy cannot undo a deny here.
resource "aws_organizations_policy" "production_user_limits" {
  name        = "osra-claude-production-limits"
  description = "osra-claude-production: nothing without a second factor, no access keys, limits removable only by the owner."
  type        = "SERVICE_CONTROL_POLICY"
  content = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "NothingWithoutSecondFactor"
        Effect   = "Deny"
        Action   = "*"
        Resource = "*"
        Condition = {
          ArnEquals    = { "aws:PrincipalArn" = local.production_user_arn }
          BoolIfExists = { "aws:MultiFactorAuthPresent" = "false" }
        }
      },
      {
        Sid      = "NoKeysForThisUser"
        Effect   = "Deny"
        Action   = ["iam:CreateAccessKey", "iam:UpdateAccessKey", "iam:CreateServiceSpecificCredential", "iam:UploadSigningCertificate", "iam:UploadSSHPublicKey"]
        Resource = local.production_user_arn
      },
      {
        Sid       = "LimitsStay"
        Effect    = "Deny"
        Action    = ["iam:PutUserPolicy", "iam:DeleteUserPolicy", "iam:DetachUserPolicy", "iam:DeactivateMFADevice", "iam:DeleteUserPermissionsBoundary"]
        Resource  = local.production_user_arn
        Condition = { ArnNotLike = { "aws:PrincipalArn" = [local.karim_sso_roles] } }
      },
    ]
  })
}

# After the user's own policies: "LimitsStay" also binds the role this root uses to write them.
resource "aws_organizations_policy_attachment" "production_user_limits" {
  policy_id = aws_organizations_policy.production_user_limits.id
  target_id = var.production_account_id

  depends_on = [aws_iam_user_policy.production_require_mfa, aws_iam_user_policy_attachment.production_admin]
}
