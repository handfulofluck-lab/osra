# Production's protections are REQUIRED, not remembered (Fable's R3 review of #765, B1). Every setting
# defaults to staging's value, so a production.tfvars that left a line out would otherwise create production
# without backups or protection and nothing would fail. With environment = "production", each rule below
# fails the plan instead. Staging creates no instance of this resource, so its plan is unchanged.
resource "terraform_data" "production_guard" {
  count = var.environment == "production" ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.db_multi_az
      error_message = "production: db_multi_az must be true."
    }
    precondition {
      condition     = !var.loadtest_mode
      error_message = "production: loadtest_mode must be false (it raises the rate limit and stubs the AI engine)."
    }
    precondition {
      condition     = var.staging_sms == null
      error_message = "production: staging_sms must be null (SMS simulator and email mirror are staging-only)."
    }
    precondition {
      condition     = var.db_backup_retention_days == 14
      error_message = "production: db_backup_retention_days must be exactly 14 (the published backup period, legal pack Schedule 5.1)."
    }
    precondition {
      condition     = var.db_deletion_protection
      error_message = "production: db_deletion_protection must be true."
    }
    precondition {
      condition     = !var.db_skip_final_snapshot
      error_message = "production: db_skip_final_snapshot must be false."
    }
    precondition {
      condition     = var.redis_transit_encryption && var.redis_failover
      error_message = "production: redis_transit_encryption and redis_failover must be true."
    }
    precondition {
      condition     = var.closed_exit || var.nat_gateway_count == 2
      error_message = "production: nat_gateway_count must be 2, or closed_exit must be true."
    }
    precondition {
      condition     = var.waf_enabled
      error_message = "production: waf_enabled must be true."
    }
    precondition {
      condition     = var.alarms_enabled && var.alarm_email != ""
      error_message = "production: alarms_enabled must be true with an alarm_email."
    }
    precondition {
      condition     = var.db_customer_kms_key && var.backup_copy_vault_arn != "" && (!var.backup_offsite_copy_enabled || (var.backup_copy_account_id != "" && !strcontains(var.backup_copy_vault_arn, ":${var.region}:") && strcontains(var.backup_copy_vault_arn, ":${var.backup_copy_account_id}:") && !contains(var.allowed_account_ids, var.backup_copy_account_id)))
      error_message = "production: database on its own KMS key in the daily backup plan, and, unless backup_offsite_copy_enabled = false, a copy in a vault in ANOTHER account and ANOTHER region (#766 item 5)."
    }
    precondition {
      condition     = var.audit_logs_enabled
      error_message = "production: audit_logs_enabled must be true (VPC flow, WAF and PostgreSQL logs; #766 item 2)."
    }
    precondition {
      condition     = var.secrets_out_of_band && var.redis_transit_encryption
      error_message = "production: secrets_out_of_band must be true (RDS-managed master password, osra_api role, Redis AUTH, verifying database TLS; #766 items 1 and 3)."
    }
    precondition {
      condition     = var.alarm_email_secondary != "" && var.alarm_email_secondary != var.alarm_email
      error_message = "production: alarm_email_secondary must be set and differ from alarm_email (#766 item 6)."
    }
    precondition {
      condition     = var.app_public_url != "" && var.email_from != ""
      error_message = "production: app_public_url and email_from must be set (#778's container-definition checker requires them)."
    }
    precondition {
      # The exact text: the API trims and lowercases this value, so " SES " would send through SES while a looser
      # rule here, and the region in ecs.tf, missed it (Codex's review of #1982).
      condition     = var.email_provider == "ses" && local.production_api_task_role_arn != null
      error_message = "production: email_provider must be exactly \"ses\", and it needs the API's task role. Set email_domain in base and apply base first; without the role every e-mail fails."
    }
    precondition {
      # Without the exit, Google would have to trust the API's own role, and the API has no route to Google (#637, #685).
      condition     = var.play_billing == null || var.closed_exit
      error_message = "production: play_billing needs closed_exit, because the exit service makes the Google Play calls (#637, #685)."
    }
    precondition {
      condition     = !var.restore_record_enabled || local.restore_record_bucket != ""
      error_message = "production: restore_record_enabled needs the bucket. Set it in base and apply base first."
    }
    precondition {
      condition     = var.signup_allowed != ""
      error_message = "production: signup_allowed must say who may create an account: the digests of the allowed addresses, or \"open\"."
    }
    precondition {
      condition     = var.alb_deletion_protection
      error_message = "production: alb_deletion_protection must be true."
    }
    precondition {
      condition     = local.https_enabled && local.dns_record_enabled
      error_message = "production: base must provide a certificate and a hosted zone (HTTPS only)."
    }
    precondition {
      condition     = !var.api_service_enabled || var.closed_exit || timecmp(var.test_plan_time != "" ? var.test_plan_time : plantimestamp(), local.team_proof_ends_at) < 0
      error_message = "production: the team's proof ended on 2 January 2027 (#637, 7987766708). The API may run again only behind the closed exit, or after a new ruling."
    }
    precondition {
      condition     = startswith(var.region, "eu-")
      error_message = "production: region must be an EU region (ADR-0030: eu-central-1)."
    }
    precondition {
      condition     = length(var.allowed_account_ids) == 1 && var.assume_role_arn != ""
      error_message = "production: pin exactly one account in allowed_account_ids and set assume_role_arn."
    }
    precondition {
      condition     = var.cors_origin != "" && !strcontains(var.cors_origin, "*")
      error_message = "production: cors_origin must name real origins (no empty value, no wildcard)."
    }
  }
}
