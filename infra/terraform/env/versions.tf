terraform {
  # Native S3 state locking (`use_lockfile`) requires Terraform 1.10 or newer.
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    # Packs functions/hourly_check.py (hourly_check.tf); the same pin as org-audit's.
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }

  # Separate key from base: `down` destroys this stack and must leave base's state untouched.
  # Same bucket and region as base, in each environment.
  # Partial backend: bucket, key and region come from backend/<env>-env.hcl, passed by up.sh as
  # `terraform init -reconfigure -backend-config=...` (issue #714). One stack, two accounts: staging's
  # bucket is committed (backend/staging-env.hcl); production's is gitignored and built from its .example.
  # encrypt and use_lockfile are fixed here so neither environment can turn them off.
  backend "s3" {
    encrypt      = true
    use_lockfile = true # S3-native locking; no DynamoDB table to pay for or maintain
  }
}

provider "aws" {
  region = var.region

  # Production runs from the management-account deployer and assumes a role inside osra-production
  # (issue #714). Empty in staging, which runs in the account the profile already points at.
  dynamic "assume_role" {
    for_each = var.assume_role_arn != "" ? [var.assume_role_arn] : []
    content {
      role_arn     = assume_role.value
      session_name = "osra-terraform-${var.environment}"
    }
  }

  # A production tfvars file pins its account, so a staging profile (or a staging tfvars leaking into a
  # production run) fails at the first API call instead of planning against the wrong account.
  allowed_account_ids = length(var.allowed_account_ids) > 0 ? var.allowed_account_ids : null

  default_tags {
    tags = local.tags
  }
}
