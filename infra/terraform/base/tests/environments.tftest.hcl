# Plan-level checks with a mocked AWS provider (#714): no credentials, no state, runs in CI.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "000000000000"
    }
  }
  mock_data "aws_route53_zone" {
    defaults = {
      zone_id = "ZSTAGING"
    }
  }
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = {
      arn = "arn:aws:iam::000000000000:oidc-provider/token.actions.githubusercontent.com"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/test"
    }
  }
  mock_resource "aws_ecr_repository" {
    defaults = {
      arn = "arn:aws:ecr:eu-central-1:000000000000:repository/test"
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:test"
    }
  }
}

mock_provider "random" {}

# The production zone's id and name servers must be known at plan time for the assertions below.
override_resource {
  target          = aws_route53_zone.api
  override_during = plan
  values = {
    zone_id      = "ZPRODUCTION"
    name_servers = ["ns-1.example", "ns-2.example", "ns-3.example", "ns-4.example"]
  }
}

# The real provider knows the validation record names at plan time; a mock does not, so supply them.
override_resource {
  target          = aws_acm_certificate.api
  override_during = plan
  values = {
    arn           = "arn:aws:acm:eu-central-1:000000000000:certificate/test"
    status        = "ISSUED"
    type          = "AMAZON_ISSUED"
    key_algorithm = "RSA_2048"
    domain_validation_options = [{
      domain_name           = "api.example.test"
      resource_record_name  = "_x.api.example.test."
      resource_record_type  = "CNAME"
      resource_record_value = "_y.acm-validations.aws."
    }]
  }
}

run "staging_defaults_are_unchanged" {
  command = plan

  variables {
    github_repo      = "owner/repo"
    github_owner_id  = "1"
    github_repo_id   = "2"
    domain_name      = "api.staging.example.test"
    hosted_zone_name = "example.test"
  }

  assert {
    condition     = length(aws_route53_zone.api) == 0 && output.hosted_zone_id == "ZSTAGING"
    error_message = "staging must look its zone up, not create one"
  }
  assert {
    condition     = aws_cloudwatch_log_group.api.retention_in_days == 14 && aws_secretsmanager_secret.jwt_secret.recovery_window_in_days == 0
    error_message = "staging log retention or secret recovery window changed"
  }
  assert {
    condition     = aws_secretsmanager_secret.database_url.description == "Prisma DATABASE_URL for the OSRA staging API"
    error_message = "staging secret descriptions must stay byte-identical (an edit would update live secrets)"
  }
  assert {
    condition     = length(aws_iam_role.bedrock_eval) == 1 && length(aws_iam_role.publish) == 1
    error_message = "staging keeps the publish and Bedrock evaluation roles"
  }
  assert {
    condition     = length(aws_ecr_repository.staging_qa_analyzer) == 0 && length(aws_iam_role.staging_qa_analyzer_publish) == 0
    error_message = "the staging analyzer publisher is opt-in"
  }
  assert {
    condition     = length(aws_budgets_budget.monthly) == 0
    error_message = "staging's budget is managed outside Terraform"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.internal_hmac_secret) == 0
    error_message = "staging sets no INTERNAL_HMAC_SECRET today"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.demo_password) == 1
    error_message = "staging's seed still needs the demo password"
  }
  assert {
    condition     = length(aws_secretsmanager_secret_version.jwt_secret) == 1 && length(aws_secretsmanager_secret.api_db_password) == 0
    error_message = "staging keeps Terraform-generated JWT and vault values"
  }
}

run "staging_qa_analyzer_publishes_to_one_immutable_repository" {
  command = plan

  variables {
    allowed_account_ids                   = [format("%012d", 0)]
    github_repo                           = "handfulofluck-lab/osra"
    github_owner_id                       = "1"
    github_repo_id                        = "2"
    staging_qa_analyzer_publisher_enabled = true
  }

  override_resource {
    target          = aws_ecr_repository.staging_qa_analyzer[0]
    override_during = plan

    values = {
      arn = "arn:aws:ecr:eu-north-1:000000000000:repository/osra-staging/qa-ai-engine"
    }
  }

  assert {
    condition     = aws_ecr_repository.staging_qa_analyzer[0].name == "osra-staging/qa-ai-engine" && aws_ecr_repository.staging_qa_analyzer[0].image_tag_mutability == "IMMUTABLE" && one(aws_ecr_repository.staging_qa_analyzer[0].image_scanning_configuration).scan_on_push
    error_message = "the analyzer repository must use immutable tags and scan images on push"
  }
  assert {
    condition     = aws_iam_role.staging_qa_analyzer_publish[0].name == "osra-staging-qa-analyzer-publish"
    error_message = "the analyzer must have a separate staging publisher role"
  }
  assert {
    condition = length(jsondecode(aws_iam_role_policy.staging_qa_analyzer_publish[0].policy).Statement) == 2 && alltrue([
      for statement in jsondecode(aws_iam_role_policy.staging_qa_analyzer_publish[0].policy).Statement :
      alltrue([for action in statement.Action : startswith(action, "ecr:") && !endswith(action, "*")]) &&
      (
        toset(statement.Action) == toset(["ecr:GetAuthorizationToken"])
        ? toset(statement.Resource) == toset(["*"])
        : toset(statement.Resource) == toset([aws_ecr_repository.staging_qa_analyzer[0].arn])
      )
    ])
    error_message = "apart from the registry login, publisher operations must be explicit and limited to the analyzer repository"
  }
}

run "staging_qa_analyzer_publisher_requires_a_pinned_account" {
  command = plan

  variables {
    github_repo                           = "handfulofluck-lab/osra"
    github_owner_id                       = "1"
    github_repo_id                        = "2"
    staging_qa_analyzer_publisher_enabled = true
  }
  expect_failures = [var.staging_qa_analyzer_publisher_enabled]
}

run "production_settings" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  assert {
    condition     = length(aws_route53_zone.api) == 1 && output.hosted_zone_id == "ZPRODUCTION" && length(output.hosted_zone_name_servers) == 4
    error_message = "production must create its own api zone and output its name servers for the delegation"
  }
  assert {
    condition     = aws_route53_record.validation["api.example.test"].zone_id == "ZPRODUCTION"
    error_message = "the certificate must validate in the production zone"
  }
  assert {
    condition     = aws_cloudwatch_log_group.api.retention_in_days == 90 && aws_secretsmanager_secret.vault_key.recovery_window_in_days == 7
    error_message = "production log retention or recovery window wrong"
  }
  assert {
    condition     = length(aws_iam_role.bedrock_eval) == 0 && length(aws_iam_role.publish) == 1 && output.bedrock_eval_role_arn == ""
    error_message = "production publishes images over OIDC but has no Bedrock evaluation role"
  }
  assert {
    condition     = length(aws_ecr_repository.staging_qa_analyzer) == 0 && length(aws_iam_role.staging_qa_analyzer_publish) == 0
    error_message = "production must not have the staging QA analyzer repository or publisher"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.internal_hmac_secret) == 1 && length(aws_secretsmanager_secret_version.internal_hmac_secret) == 0 && length(random_password.internal_hmac) == 0 && output.internal_hmac_secret_fingerprint == ""
    error_message = "production needs the INTERNAL_HMAC_SECRET container, with its value written out of band, never in state (#781 review B2)"
  }
  assert {
    condition     = aws_budgets_budget.monthly[0].limit_amount == "400" && length(aws_budgets_budget.monthly[0].notification) == 3
    error_message = "production budget must be US$400 with three notifications"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.demo_password) == 0 && length(random_password.demo) == 0 && output.demo_password_secret_arn == null
    error_message = "production must have no demo password (#766 item 6)"
  }
  assert {
    condition     = length(random_password.jwt) == 0 && length(random_id.vault_key) == 0 && length(aws_secretsmanager_secret_version.jwt_secret) == 0 && length(aws_secretsmanager_secret_version.vault_key) == 0
    error_message = "production keeps JWT_SECRET and VAULT_KEY out of state (#766 item 1)"
  }
  assert {
    condition     = length(random_password.jwt) + length(random_id.vault_key) + length(random_password.demo) + length(random_password.internal_hmac) == 0
    error_message = "a production plan must create no random value in base: every secret is generated out of band (#781 review B2)"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.api_db_password) == 1 && length(aws_secretsmanager_secret.redis_url) == 1 && length(aws_secretsmanager_secret.redis_auth_token) == 1
    error_message = "production needs the containers production-secrets.sh fills"
  }
  assert {
    condition     = length(aws_guardduty_detector.main) == 1 && length(aws_guardduty_detector_feature.rds_login) == 1
    error_message = "production needs GuardDuty with RDS login monitoring (#766 item 2)"
  }
  assert {
    condition     = aws_ecr_repository.api.image_tag_mutability == "IMMUTABLE" && aws_ecr_repository.api.image_scanning_configuration[0].scan_on_push && !aws_ecr_repository.api.force_delete
    error_message = "production's image repository must be immutable, scanned on push and never force-deleted (#766 item 12)"
  }
}

run "zone_creation_needs_a_name" {
  command = plan

  variables {
    create_hosted_zone = true
  }

  expect_failures = [var.create_hosted_zone]
}

# B1: production without any one protection fails to plan.

run "production_requires_secret_recovery_window_days" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 0
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_budget_limit_usd" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 0
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_bedrock_eval_role_enabled" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = true
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_internal_hmac_secret_enabled" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = false
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_region" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "us-east-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_assume_role_arn" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = ""
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_log_retention_days" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 30
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_keeps_logs_at_most_90_days" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 365
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_alarm_email_secondary" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_secrets_out_of_band" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_guardduty_enabled" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_a_different_secondary_address" {
  command = plan

  variables {
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "alerts@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "environment_must_be_staging_or_production" {
  command = plan

  variables {
    environment = "prod"
  }

  expect_failures = [var.environment]
}

# Production e-mail (email.tf). The bounce domain must sit in the zone this stack owns, and the role may
# send as this domain and do nothing else.
run "production_email" {
  command = plan

  variables {
    email_domain                 = "example.test"
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  override_resource {
    target          = aws_sesv2_email_identity.domain
    override_during = plan
    values = {
      dkim_signing_attributes = { tokens = ["t1", "t2", "t3"] }
    }
  }

  assert {
    condition = (
      aws_sesv2_email_identity.domain[0].email_identity == "example.test" &&
      aws_sesv2_email_identity_mail_from_attributes.domain[0].mail_from_domain == "bounce.api.example.test" &&
      aws_route53_record.email_mail_from_mx[0].zone_id == "ZPRODUCTION" &&
      tolist(aws_route53_record.email_mail_from_mx[0].records)[0] == "10 feedback-smtp.eu-central-1.amazonses.com"
    )
    error_message = "production e-mail must send as email_domain, with bounces on a name in the zone this account owns"
  }
  assert {
    condition = jsondecode(aws_iam_role_policy.api_task_send_email[0].policy).Statement == [{
      Sid       = "SendEmailAsDomain"
      Effect    = "Allow"
      Action    = ["ses:SendEmail"]
      Resource  = ["arn:aws:ses:eu-central-1:000000000000:identity/example.test"]
      Condition = { StringLike = { "ses:FromAddress" = "*@example.test" } }
    }]
    error_message = "the API's task role may only send e-mail as email_domain"
  }
  assert {
    condition     = aws_iam_role.api_task[0].name == "osra-production-api-task" && jsondecode(aws_iam_role.api_task[0].assume_role_policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "000000000000"
    error_message = "the task role keeps the name check-production-taskdef.mjs accepts, and only this account's tasks may assume it"
  }
  assert {
    condition     = toset(aws_sesv2_account_suppression_attributes.main[0].suppressed_reasons) == toset(["BOUNCE", "COMPLAINT"])
    error_message = "addresses that bounced or complained must never be mailed again"
  }
  assert {
    condition     = output.email_dkim_records["t1._domainkey.example.test"] == "t1.dkim.amazonses.com" && length(output.email_dkim_records) == 3
    error_message = "base must print the three DKIM records for the parent zone"
  }
}

run "production_email_needs_a_zone_under_the_domain" {
  command = plan

  variables {
    email_domain                 = "other.test"
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [aws_sesv2_email_identity.domain]
}

run "no_email_resources_outside_production" {
  command = plan

  variables {
    email_domain = "example.test"
  }

  assert {
    condition     = length(aws_sesv2_email_identity.domain) == 0 && length(aws_iam_role.api_task) == 0 && output.api_task_role_arn == ""
    error_message = "staging's e-mail identity lives elsewhere; email_domain must create nothing here"
  }
}

run "production_ai_release_store" {
  command = plan

  variables {
    ai_engine_enabled            = true
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  assert {
    condition = (
      aws_ecr_repository.ai_engine[0].name == "osra-production/ai-engine" &&
      aws_ecr_repository.ai_engine[0].image_tag_mutability == "IMMUTABLE" &&
      aws_s3_bucket.ai_releases[0].bucket == "osra-production-ai-releases-000000000000" &&
      aws_s3_bucket_versioning.ai_releases[0].versioning_configuration[0].status == "Enabled" &&
      aws_s3_bucket_public_access_block.ai_releases[0].restrict_public_buckets
    )
    error_message = "released models and images must be private and must not be replaceable"
  }
}

run "ai_release_store_is_production_only" {
  command = plan

  variables {
    ai_engine_enabled = true
  }

  assert {
    condition     = length(aws_ecr_repository.ai_engine) == 0 && length(aws_s3_bucket.ai_releases) == 0
    error_message = "ai_engine_enabled must create nothing outside production"
  }
}

run "roles_have_no_upper_limit_by_default" {
  command = plan

  variables {
    github_repo     = "owner/repo"
    github_owner_id = "1"
    github_repo_id  = "2"
  }

  assert {
    condition     = aws_iam_role.execution.permissions_boundary == null && aws_iam_role.publish[0].permissions_boundary == null
    error_message = "without the setting the roles stay as they are"
  }
}

run "roles_take_the_upper_limit" {
  command = plan

  variables {
    allowed_account_ids                   = [format("%012d", 0)]
    github_repo                           = "handfulofluck-lab/osra"
    github_owner_id                       = "1"
    github_repo_id                        = "2"
    staging_qa_analyzer_publisher_enabled = true
    permissions_boundary_arn              = "arn:aws:iam::000000000000:policy/team/test-limit"
  }

  assert {
    condition = alltrue([for role in [aws_iam_role.execution, aws_iam_role.publish[0], aws_iam_role.bedrock_eval[0], aws_iam_role.staging_qa_analyzer_publish[0]] :
      role.permissions_boundary == "arn:aws:iam::000000000000:policy/team/test-limit"
    ])
    error_message = "every role of the staging base stack carries the upper limit"
  }

  # Mutant: a new role without the line. Counted in the source, so it also covers roles that are off in this run.
  assert {
    condition = alltrue([for f in fileset(path.module, "*.tf") :
      length(regexall("(?m)^resource \"aws_iam_role\" ", file("${path.module}/${f}"))) == length(regexall("(?m)^  permissions_boundary += var\\.permissions_boundary_arn", file("${path.module}/${f}")))
    ])
    error_message = "every role of this stack takes the upper limit from permissions_boundary_arn"
  }
}

run "role_upper_limit_must_be_a_policy_arn" {
  command = plan

  variables {
    permissions_boundary_arn = "osra-limit"
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "role_upper_limit_needs_a_policy_name" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/team/"
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "restore_record_is_written_once" {
  command = plan

  # Known only after an apply otherwise.
  override_resource {
    target          = aws_iam_role.api_task
    override_during = plan
    values          = { arn = "arn:aws:iam::000000000000:role/osra-production-api-task" }
  }

  variables {
    restore_record_enabled       = true
    email_domain                 = "example.test"
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  assert {
    condition     = output.restore_record_bucket == "osra-production-restore-record-000000000000" && aws_s3_bucket.restore_record[0].bucket == "osra-production-restore-record-000000000000" && aws_s3_bucket_public_access_block.restore_record[0].restrict_public_buckets
    error_message = "the record needs a private bucket of its own"
  }
  assert {
    condition     = one(one(aws_s3_bucket_lifecycle_configuration.restore_record[0].rule).expiration).days == 21
    error_message = "the record must outlive the 14 days of backups and then go (Ahmed: 21 days)"
  }
  assert {
    condition = [for s in jsondecode(aws_s3_bucket_policy.restore_record[0].policy).Statement : [s.Sid, s.Effect, s.Principal, s.Action, try(s.Condition, null)]] == [
      ["DenyInsecureTransport", "Deny", "*", "s3:*", { Bool = { "aws:SecureTransport" = "false" } }],
      ["WriteOnlyUnderAFreeName", "Deny", "*", "s3:PutObject", { Null = { "s3:if-none-match" = "true" } }],
      ["NobodyDeletes", "Deny", "*", ["s3:DeleteObject", "s3:DeleteObjectVersion"], null],
      ["OnlyTheApiReadsAndWrites", "Deny", "*", ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:ListBucket"], { ArnNotEquals = { "aws:PrincipalArn" = "arn:aws:iam::000000000000:role/osra-production-api-task" } }],
    ]
    error_message = "nobody may overwrite or delete a file of the record, and only the API may read or write one"
  }
  assert {
    condition = jsondecode(aws_iam_role_policy.api_task_restore_record[0].policy).Statement == [
      { Sid = "ReadAndWriteFiles", Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject"], Resource = "arn:aws:s3:::osra-production-restore-record-000000000000/restore-record/*" },
      { Sid = "ListFiles", Effect = "Allow", Action = ["s3:ListBucket"], Resource = "arn:aws:s3:::osra-production-restore-record-000000000000" },
    ]
    error_message = "the API may list, read and write the record, and nothing else"
  }
}

run "restore_record_needs_the_task_role" {
  command = plan

  variables {
    restore_record_enabled       = true
    environment                  = "production"
    region                       = "eu-central-1"
    domain_name                  = "api.example.test"
    hosted_zone_name             = "api.example.test"
    create_hosted_zone           = true
    github_repo                  = "owner/repo"
    github_owner_id              = "1"
    github_repo_id               = "2"
    bedrock_eval_role_enabled    = false
    log_retention_days           = 90
    secret_recovery_window_days  = 7
    budget_limit_usd             = 400
    internal_hmac_secret_enabled = true
    alarm_email                  = "alerts@example.test"
    alarm_email_secondary        = "oncall@example.test"
    secrets_out_of_band          = true
    guardduty_enabled            = true
    allowed_account_ids          = ["000000000000"]
    assume_role_arn              = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [aws_s3_bucket.restore_record]
}

run "restore_record_is_production_only" {
  command = plan

  variables {
    restore_record_enabled = true
    email_domain           = "example.test"
  }

  assert {
    condition     = length(aws_s3_bucket.restore_record) == 0 && length(aws_iam_role_policy.api_task_restore_record) == 0 && output.restore_record_bucket == ""
    error_message = "restore_record_enabled must create nothing outside production"
  }
}
