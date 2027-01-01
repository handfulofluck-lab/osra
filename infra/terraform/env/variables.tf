variable "region" {
  description = "AWS region for this regional stack (ADR-0028: one independent stack per market)."
  type        = string
  default     = "eu-north-1"
}

variable "project" {
  description = "Project name used in resource names and tags."
  type        = string
  default     = "osra"
}

variable "environment" {
  description = "Deployment environment used in resource names and tags. \"production\" arms production_guard.tf; up.sh passes it explicitly for production runs."
  type        = string
  default     = "staging"

  # A misspelling ("prod") would otherwise skip the production guard entirely (Fable, #765 re-review).
  validation {
    condition     = contains(["staging", "production", "loadtest"], var.environment)
    error_message = "environment must be exactly staging, production or loadtest (the throw-away load-test stack, loadtest.sh)."
  }
}

variable "api_image" {
  description = "Full API image reference including tag, e.g. <account>.dkr.ecr.eu-north-1.amazonaws.com/osra-staging/api:staging. Deliberately has no default so a stack can never deploy an accidental image."
  type        = string

  validation {
    condition     = length(trimspace(var.api_image)) > 0
    error_message = "api_image must be a non-empty container image reference."
  }
}

variable "api_cpu" {
  description = "Fargate task CPU units (1024 = 1 vCPU). 512 = 0.5 vCPU."
  type        = number
  default     = 512

  validation {
    condition     = contains([256, 512, 1024, 2048, 4096], var.api_cpu)
    error_message = "api_cpu must be one of the Fargate CPU values: 256, 512, 1024, 2048, 4096."
  }
}

variable "api_memory" {
  description = "Fargate task memory in MiB. 1024 pairs with cpu = 512 (ADR-0028's minimum-size API task)."
  type        = number
  default     = 1024

  validation {
    condition     = var.api_memory >= 512 && var.api_memory <= 30720
    error_message = "api_memory must be between 512 and 30720 MiB."
  }
}

variable "api_service_enabled" {
  description = "Create the ECS service. up.sh applies with this false, seeds the database, then applies again — the API exits at boot on an empty schema and Terraform waits for a service to stabilise."
  type        = bool
  default     = true
}

variable "db_instance_class" {
  description = "RDS PostgreSQL instance class. db.t4g.micro is the cheapest Graviton class that supports Multi-AZ."
  type        = string
  default     = "db.t4g.micro"
}

variable "db_multi_az" {
  description = "Run a standby in a second AZ. Off for on-demand staging: a test run gains nothing from a standby and it is the slowest part of an apply. Production MUST set this to true."
  type        = bool
  default     = false
}

variable "redis_node_type" {
  description = "ElastiCache node type (ADR-0028 names ElastiCache Valkey for fan-out and revocation flags)."
  type        = string
  default     = "cache.t4g.micro"
}

variable "allowed_cidrs" {
  description = "CIDR ranges allowed to reach the ALB. Default is public because release-mode staging serves test builds; in non-release mode 0.0.0.0/0 is refused because port 80 would carry the API in cleartext."
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.allowed_cidrs) > 0
    error_message = "allowed_cidrs must contain at least one CIDR."
  }
}

variable "cors_origin" {
  description = "Optional comma-separated CORS allowlist for browser callers. Empty leaves the API's permissive staging default, so set it once the parent web app has an origin."
  type        = string
  default     = ""
}

variable "push_enabled" {
  description = "Map the FCM service account secret into the API task (roadmap 1.5). Set it only after the secret has a value: ECS cannot resolve a secret with no version, and the task would fail to start."
  type        = bool
  default     = false
}

variable "apns_enabled" {
  description = "Map the APNs key secret and the APNS_* settings into the API task (#695). Set it only after the secret has a value, for the same reason as push_enabled."
  type        = bool
  default     = false
}

variable "apns_key_id" {
  description = "Apple's 10-character id of the APNs key. From tfvars only, never a literal in the repo. Required when apns_enabled."
  type        = string
  default     = ""

  validation {
    condition     = var.apns_key_id == "" || can(regex("^[A-Z0-9]{10}$", var.apns_key_id))
    error_message = "apns_key_id must be empty or Apple's 10-character key id."
  }
}

variable "apns_team_id" {
  description = "Apple developer team id (10 characters). From tfvars only. Required when apns_enabled."
  type        = string
  default     = ""

  validation {
    condition     = var.apns_team_id == "" || can(regex("^[A-Z0-9]{10}$", var.apns_team_id))
    error_message = "apns_team_id must be empty or Apple's 10-character team id."
  }
}

variable "apns_bundle_id" {
  description = "Bundle id of the parent app: the APNs topic of parent alerts (apns.ts)."
  type        = string
  default     = "com.osratech.parent"
}

variable "apns_device_bundle_id" {
  description = "Bundle id of the iOS child agent: the APNs topic of device wakes (apns.ts)."
  type        = string
  default     = "com.osratech.child"
}

variable "apns_env" {
  description = "Apple's push address: \"production\" (TestFlight/store builds) or \"sandbox\" (Xcode/debug builds, as the test iPhone's). The production stack refuses \"sandbox\"."
  type        = string
  default     = "production"

  validation {
    condition     = contains(["production", "sandbox"], var.apns_env)
    error_message = "apns_env must be \"production\" or \"sandbox\"."
  }
}

variable "apns_secret_json" {
  description = "The APNs secret holds one JSON value {\"p8\",\"keyId\",\"teamId\"}: map all three from it instead of apns_key_id/apns_team_id. The production stack refuses it."
  type        = bool
  default     = false
}

# --- Account wiring (issue #714). Staging leaves all of these at their defaults. ---

variable "assume_role_arn" {
  description = "Role the provider (and the backend file) assumes. Empty in staging; production names the deploy role inside osra-production."
  type        = string
  default     = ""

  validation {
    condition     = var.assume_role_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.assume_role_arn))
    error_message = "assume_role_arn must be empty or an IAM role ARN."
  }
}

variable "allowed_account_ids" {
  description = "Account IDs this stack may touch. Empty = no check (staging). Production pins its own account so a wrong profile fails before planning."
  type        = list(string)
  default     = []
}

variable "state_bucket" {
  description = "Bucket holding base's state (must match backend/<env>-base.hcl)."
  type        = string
  default     = "osra-terraform-state-222207908538-eu-north-1"
}

variable "state_region" {
  description = "Region of state_bucket."
  type        = string
  default     = "eu-north-1"
}

variable "base_state_key" {
  description = "Key of base's state in state_bucket."
  type        = string
  default     = "staging/base/terraform.tfstate"
}

# --- Production settings (issue #714): every default is today's staging value. ---

variable "nat_gateway_count" {
  description = "NAT gateways: 1 (staging, cost over HA) or 2 (production, one per AZ so losing an AZ does not cut the tasks' outbound path to Secrets Manager, ECR and FCM)."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2], var.nat_gateway_count)
    error_message = "nat_gateway_count must be 1 or 2."
  }
}

variable "db_allocated_storage" {
  description = "RDS gp3 storage in GiB."
  type        = number
  default     = 20
}

variable "db_max_allocated_storage" {
  description = "Storage autoscaling ceiling in GiB; 0 turns autoscaling off (staging)."
  type        = number
  default     = 0
}

variable "db_backup_retention_days" {
  description = "Automated backups and point-in-time restore window. 0 in throwaway staging; production MUST be above 0 (14)."
  type        = number
  default     = 0

  validation {
    condition     = var.db_backup_retention_days >= 0 && var.db_backup_retention_days <= 35
    error_message = "db_backup_retention_days must be 0-35."
  }
}

variable "db_deletion_protection" {
  description = "RDS deletion protection. Off so staging's `down` is one command; production MUST be on."
  type        = bool
  default     = false
}

variable "db_skip_final_snapshot" {
  description = "Skip the final snapshot on destroy. True for staging; production MUST be false."
  type        = bool
  default     = true
}

variable "db_performance_insights" {
  description = "Performance Insights (7-day retention, the free tier). Off in staging."
  type        = bool
  default     = false
}

variable "db_backup_window" {
  description = "Daily UTC backup window (hh24:mi-hh24:mi) or null for AWS's choice. Production: 23:00-23:30 UTC = 03:00 UAE."
  type        = string
  default     = null
}

variable "db_maintenance_window" {
  description = "Weekly UTC maintenance window (ddd:hh24:mi-ddd:hh24:mi) or null for AWS's choice."
  type        = string
  default     = null
}

variable "redis_num_nodes" {
  description = "Cache nodes in the replication group: 1 in staging, 2 (primary + replica in another AZ) in production."
  type        = number
  default     = 1

  validation {
    condition     = var.redis_num_nodes >= 1 && var.redis_num_nodes <= 3
    error_message = "redis_num_nodes must be 1-3."
  }
}

variable "redis_failover" {
  description = "Automatic failover and Multi-AZ for the cache. Needs redis_num_nodes >= 2."
  type        = bool
  default     = false

  validation {
    condition     = !var.redis_failover || var.redis_num_nodes >= 2
    error_message = "redis_failover needs redis_num_nodes >= 2."
  }
}

variable "redis_transit_encryption" {
  description = "TLS between the API and the cache. The API then gets a rediss:// URL (ioredis turns TLS on for that scheme). Off in staging."
  type        = bool
  default     = false
}

variable "api_min_count" {
  description = "Minimum (and initial) API task count. ADR-0028's floor is 2."
  type        = number
  default     = 2

  validation {
    condition     = var.api_min_count >= 2
    error_message = "api_min_count must be at least 2 (ADR-0028: one task can die without an outage)."
  }
}

variable "api_requests_per_target" {
  description = "Autoscaling target in load-balancer requests per API task per minute (ADR-0056). 1000 in staging; production sets 2400 (40 req/s, about 60% of a task's measured healthy throughput)."
  type        = number
  default     = 1000

  validation {
    condition     = var.api_requests_per_target >= 100 && var.api_requests_per_target <= 6000
    error_message = "api_requests_per_target must be between 100 and 6000 requests per task per minute."
  }
}

variable "api_command_wait_max_open" {
  description = "How many computers may wait for a command at one API task (#2354, command_wait.tf). 0 = nobody waits. A usage limit: Karim agrees the number before it is set anywhere."
  type        = number
  default     = 0

  validation {
    condition     = var.api_command_wait_max_open == floor(var.api_command_wait_max_open) && var.api_command_wait_max_open >= 0 && var.api_command_wait_max_open <= 2000
    error_message = "api_command_wait_max_open must be a whole number from 0 to 2000 (2000 is the most that was measured)."
  }
}

variable "api_deployment_maximum_percent" {
  description = "How many API tasks may run during a deployment, in percent of the desired count. 200 doubles them; production uses 150, because each task may need up to 22 database connections (production.tfvars.example)."
  type        = number
  default     = 200

  validation {
    # The service keeps 100% healthy and ECS rounds down: below 150 a service of 2 tasks could never start a new one.
    condition     = var.api_deployment_maximum_percent >= 150 && var.api_deployment_maximum_percent <= 200
    error_message = "api_deployment_maximum_percent must be between 150 and 200."
  }
}

variable "api_max_count" {
  description = "Autoscaling ceiling for API tasks: 4 in staging; production sizes it from expected peak (ADR-0056) and from the connections its database allows (production.tfvars.example)."
  type        = number
  default     = 4

  validation {
    condition     = var.api_max_count >= var.api_min_count
    error_message = "api_max_count must be >= api_min_count."
  }
}

variable "container_insights" {
  description = "ECS Container Insights (per-metric charge). Off in staging."
  type        = bool
  default     = false
}

variable "alb_deletion_protection" {
  description = "ALB deletion protection. Off so staging's `down` works; on in production."
  type        = bool
  default     = false
}

variable "waf_enabled" {
  description = "Attach a WAFv2 web ACL to the ALB: AWS managed Common, KnownBadInputs and IP-reputation rules plus a per-IP rate rule. Production requires it; staging turns it on in terraform.tfvars (2 Dec 2026). Default off so other stacks (load test) stay unchanged."
  type        = bool
  default     = false
}

variable "device_hostname_enabled" {
  description = "Serve routine child-device check-ins on devices.<api domain>, a second ALB without WAF that forwards only those routes (#1398). Needs release mode (certificate + DNS)."
  type        = bool
  default     = false
}

variable "waf_rate_limit" {
  description = "Requests per 5 minutes per client IP before the rate rule matches."
  type        = number
  default     = 2000
}

variable "waf_rate_action" {
  description = "What the rate rule does on a match: count (first weeks, to learn real traffic) or block."
  type        = string
  default     = "count"

  validation {
    condition     = contains(["count", "block"], var.waf_rate_action)
    error_message = "waf_rate_action must be count or block."
  }
}

variable "alarms_enabled" {
  description = "Create the SNS alarm topic and the ALB, ECS, RDS and Redis alarms. Off in staging, where the Redis memory alarm still exists without an action."
  type        = bool
  default     = false
}

variable "alarm_email" {
  description = "Address subscribed to the alarm topic. Set it only in the gitignored tfvars; never commit an address. Empty = topic without subscribers."
  type        = string
  default     = ""
  sensitive   = true
}

variable "alarm_email_secondary" {
  description = "A second, different address for the same alerts, so one missed inbox cannot hide an outage (#766 item 6). Gitignored tfvars only. Production requires it."
  type        = string
  default     = ""
  sensitive   = true
}

variable "secrets_out_of_band" {
  description = "Keep secret VALUES out of Terraform state (#766 items 1 and 3): JWT_SECRET, VAULT_KEY, the API's database password and the Redis AUTH token are generated by production-secrets.sh and written straight to Secrets Manager. Production MUST be true; staging keeps Terraform-generated values so `up` stays one command."
  type        = bool
  default     = false
}

variable "app_public_url" {
  description = "Public URL of the parent web app, used in e-mail links (APP_PUBLIC_URL). Empty = not set."
  type        = string
  default     = ""
}

variable "email_provider" {
  description = "EMAIL_PROVIDER for the API (\"ses\" or \"resend\"); empty = e-mail off."
  type        = string
  default     = ""
}

variable "email_from" {
  description = "EMAIL_FROM for the API, e.g. \"OSRA <no-reply@osratech.com>\". Empty = not set."
  type        = string
  default     = ""
}

variable "signup_allowed" {
  description = "Who may create an account (SIGNUP_ALLOWED_SHA256): \"open\", or up to 100 SHA-256 digests of the allowed e-mail addresses (trimmed, lower case), separated by commas. Empty = not set, which leaves sign-up open; production MUST set it."
  type        = string
  default     = ""

  validation {
    # Entry by entry: Terraform's regex engine refuses one pattern for the whole list (over 1,000 repeats).
    condition = contains(["", "open"], var.signup_allowed) || (
      length(split(",", var.signup_allowed)) <= 100 &&
      alltrue([for d in split(",", var.signup_allowed) : can(regex("^[0-9a-f]{64}$", d))])
    )
    error_message = "signup_allowed must be \"open\" or 1 to 100 SHA-256 digests (64 lower-case hex characters), separated by commas without spaces."
  }
}

variable "audit_logs_enabled" {
  description = "VPC flow logs, WAF logs (credentials and query strings redacted) and PostgreSQL log export, each kept exactly 90 days (#766 item 2); ALB access logs stay off because the WebSocket ticket is in the query string. Production MUST be true; staging turns them on in terraform.tfvars (2 Dec 2026). Default off so other stacks (load test) stay unchanged."
  type        = bool
  default     = false
}

variable "db_customer_kms_key" {
  description = "Encrypt PostgreSQL with this stack's own KMS key instead of aws/rds, so its backups can be copied to another account (#766 item 5). Changing it REPLACES the instance. Production MUST be true."
  type        = bool
  default     = false
}

variable "backup_copy_account_id" {
  description = "Account that holds the off-site backup copy (the management account). Empty = no copy."
  type        = string
  default     = ""
}

variable "backup_offsite_copy_enabled" {
  description = "Copy each daily backup to backup_copy_vault_arn (another account and EU region). false = the daily backup stays in this account and region only; the vault ARN still selects the AWS Backup plan."
  type        = bool
  default     = true
}

variable "backup_copy_vault_arn" {
  description = "Backup vault in another account and region that receives a copy of each daily backup (org-audit output backup_copy_vault_arn). Empty = no AWS Backup plan."
  type        = string
  default     = ""

  validation {
    condition     = var.backup_copy_vault_arn == "" || can(regex("^arn:aws:backup:eu-[a-z]+-[0-9]:[0-9]{12}:backup-vault:", var.backup_copy_vault_arn))
    error_message = "backup_copy_vault_arn must be a backup vault ARN in an EU region."
  }
}
variable "staging_qa_analyzer" {
  description = "Optional staging-only synthetic QA analyzer. Secret references are Stockholm ARNs with operator-provisioned values."
  type = object({
    image_digest              = string
    frankfurt_vpc_cidr        = string
    prompt_secret_arn         = string
    approval_secret_arn       = string
    pairing_secret_arn        = string
    armed                     = optional(bool, false)
    allow_synthetic_pair_text = optional(bool, false)
    allow_android_sources     = optional(bool, false)
    own_model_task_size       = optional(bool, false)
    engine                    = optional(string, "bedrock")
    # #1319 Task 6: lets a staging QA parent mark their own email verified (API refuses outside staging scope).
    email_verification_fixture = optional(bool, false)
  })
  default  = null
  nullable = true

  validation {
    condition     = var.staging_qa_analyzer == null ? true : contains(["bedrock", "own", "both"], var.staging_qa_analyzer.engine)
    error_message = "staging_qa_analyzer.engine must be bedrock, own or both."
  }

  validation {
    condition = var.staging_qa_analyzer == null ? true : (
      var.environment == "staging" &&
      var.region == "eu-north-1" &&
      var.assume_role_arn == "" &&
      length(var.allowed_account_ids) == 1 &&
      can(regex("^sha256:[a-f0-9]{64}$", var.staging_qa_analyzer.image_digest)) &&
      can(cidrnetmask(var.staging_qa_analyzer.frankfurt_vpc_cidr))
    )
    error_message = "QA analyzer requires Stockholm staging, a pinned account and image digest, and an IPv4 CIDR for the Frankfurt endpoint VPC."
  }

  validation {
    condition = var.staging_qa_analyzer == null ? true : (
      length(toset([
        var.staging_qa_analyzer.prompt_secret_arn,
        var.staging_qa_analyzer.approval_secret_arn,
        var.staging_qa_analyzer.pairing_secret_arn,
      ])) == 3 &&
      alltrue([
        for arn in [
          var.staging_qa_analyzer.prompt_secret_arn,
          var.staging_qa_analyzer.approval_secret_arn,
          var.staging_qa_analyzer.pairing_secret_arn,
        ] : startswith(arn, "arn:aws:secretsmanager:eu-north-1:${try(tolist(var.allowed_account_ids)[0], "")}:secret:")
      ])
    )
    error_message = "QA prompt, approval, and pairing must use separate full Secrets Manager references in the pinned Stockholm staging account."
  }
}

variable "staging_sms" {
  description = "Optional staging-only AWS End User Messaging SMS v2 sender (#1305 B3; real parent-phone codes 10 Dec). Refused outside Stockholm staging. Every field is optional: the simulator + email mirror, or real sandbox SMS from Frankfurt to verified destination numbers."
  type = object({
    origination_identity    = optional(string)
    email_mirror_secret_arn = optional(string)
    # Region the API sends SMS from (AWS_SMS_REGION). Frankfurt holds the sandbox verified destination numbers.
    sms_region = optional(string, "eu-north-1")
    # ISO country list for parent phone numbers (SMS_ALLOWED_COUNTRIES); null keeps the API default.
    allowed_countries = optional(string)
    # Secrets Manager ARN of the HMAC key for SMS codes (SMS_CODE_HMAC_SECRET, required when NODE_ENV=production).
    code_hmac_secret_arn = optional(string)
  })
  default  = null
  nullable = true

  validation {
    condition = var.staging_sms == null ? true : (
      var.environment == "staging" &&
      var.region == "eu-north-1" &&
      var.assume_role_arn == "" &&
      length(var.allowed_account_ids) == 1 &&
      contains(["eu-north-1", "eu-central-1"], var.staging_sms.sms_region) &&
      (var.staging_sms.origination_identity == null ? true : can(regex("^phone-[a-z0-9]+$", var.staging_sms.origination_identity))) &&
      (var.staging_sms.allowed_countries == null ? true : can(regex("^[A-Z]{2}(,[A-Z]{2})*$", var.staging_sms.allowed_countries))) &&
      (var.staging_sms.email_mirror_secret_arn == null ? true : startswith(
        var.staging_sms.email_mirror_secret_arn,
        "arn:aws:secretsmanager:eu-north-1:${try(tolist(var.allowed_account_ids)[0], "")}:secret:osra-staging/sms-email-mirror-",
      )) &&
      (var.staging_sms.code_hmac_secret_arn == null ? true : startswith(
        var.staging_sms.code_hmac_secret_arn,
        "arn:aws:secretsmanager:eu-north-1:${try(tolist(var.allowed_account_ids)[0], "")}:secret:osra-staging/sms-code-hmac-",
      ))
    )
    error_message = "staging_sms requires Stockholm staging and a pinned account; sms_region must be eu-north-1 or eu-central-1, origination_identity a phone-* id, allowed_countries a comma list of ISO codes, and the secrets the full osra-staging/sms-email-mirror-* and osra-staging/sms-code-hmac-* Secrets Manager ARNs."
  }
}

variable "staging_whatsapp" {
  description = "Optional live WhatsApp verification and sign-in codes for Stockholm staging. Use the AWS End User Messaging Social phone number ID linked in Frankfurt in the pinned staging account."
  type = object({
    phone_number_id    = string
    template_name      = optional(string, "osra_verification_code")
    template_language  = optional(string, "en")
    template_languages = optional(set(string), [])
  })
  default  = null
  nullable = true

  validation {
    condition = var.staging_whatsapp == null ? true : (
      var.environment == "staging" &&
      var.region == "eu-north-1" &&
      var.assume_role_arn == "" &&
      length(var.allowed_account_ids) == 1 &&
      can(regex("^phone-number-id-[0-9a-zA-Z]{1,99}$", var.staging_whatsapp.phone_number_id)) &&
      can(regex("^[a-z0-9_]{1,64}$", var.staging_whatsapp.template_name)) &&
      can(regex("^[a-z]{2}(_[A-Z]{2})?$", var.staging_whatsapp.template_language)) &&
      alltrue([for language in var.staging_whatsapp.template_languages : contains(["en", "ar", "fr", "id", "ms", "tr", "ur"], language)])
    )
    error_message = "staging_whatsapp requires Stockholm staging, one pinned account, a concrete AWS phone-number-id, and an authentication template with a Meta language code. Approved template languages must be drawn from en, ar, fr, id, ms, tr, and ur."
  }
}

variable "ai_engine" {
  description = "Production's private AI service (ai_engine.tf, ADR-0077): the image digest, the release record it serves, and the serving configurations the API accepts. Null = no service, and the API scores with its local rules."
  type = object({
    image_digest           = string
    release                = string
    release_sha256         = string
    approval_sha256        = optional(string, "") # empty: the release can be proved, not served
    serving_config_sha256  = string
    accepted_config_sha256 = list(string)
    tasks                  = optional(number, 1)
  })
  default = null

  validation {
    condition = var.ai_engine == null ? true : (
      var.environment == "production" &&
      can(regex("^sha256:[0-9a-f]{64}$", var.ai_engine.image_digest)) &&
      can(regex("^release-[a-z0-9.-]+\\.json$", var.ai_engine.release)) &&
      can(regex("^[0-9a-f]{64}$", var.ai_engine.release_sha256)) &&
      can(regex("^([0-9a-f]{64})?$", var.ai_engine.approval_sha256)) &&
      contains([1, 2], length(var.ai_engine.accepted_config_sha256)) &&
      alltrue([for sha in var.ai_engine.accepted_config_sha256 : can(regex("^[0-9a-f]{64}$", sha))]) &&
      contains(var.ai_engine.accepted_config_sha256, var.ai_engine.serving_config_sha256) &&
      contains([1, 2], var.ai_engine.tasks)
    )
    error_message = "ai_engine is for production only. It needs an image digest, a release-*.json name with its SHA-256, an approval SHA-256 or none, one or two accepted serving configurations that include the one being served, and 1 or 2 tasks."
  }
}

variable "closed_exit" {
  description = "Production: the API's tasks get no route to the internet, only a small service that sends the push messages (closed_exit.tf, ADR-0077 D1). It uses the network pieces that come with ai_engine."
  type        = bool
  default     = false

  validation {
    condition     = !var.closed_exit || (var.environment == "production" && var.ai_engine != null)
    error_message = "closed_exit is for production only and needs ai_engine, whose private AWS endpoints it uses."
  }

  validation {
    condition     = !var.closed_exit || var.push_enabled
    error_message = "closed_exit needs push_enabled: the exit's only task is to send pushes, and it does not start without the Google key."
  }
}

variable "restore_record_enabled" {
  description = "Production: the API copies deletions, withdrawals and ended sign-ins out of the database, and does not start on a database that is older than that record (restore_record.tf). Base must have restore_record_enabled first."
  type        = bool
  default     = false

  validation {
    condition     = !var.restore_record_enabled || var.environment == "production"
    error_message = "restore_record_enabled is for production only."
  }
}

variable "db_restored_as" {
  description = "Only after a restore: the end of the restored database's name, <prefix>-postgres-<this>. Set it together with the import of that database (README, 'After a restore'). Empty = the first database."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^([a-z0-9]{1,20})?$", var.db_restored_as))
    error_message = "db_restored_as is 1 to 20 small letters and digits, such as r20270106."
  }
}

variable "restore_id" {
  description = "The word of the last restore: a new one for each, the same that the replay got. Empty = never restored. Keep it until the next restore, or the API does not start."
  type        = string
  default     = ""

  validation {
    condition     = var.restore_id == "" || (var.restore_record_enabled && can(regex("^[A-Za-z0-9._:-]{1,64}$", var.restore_id)))
    error_message = "restore_id needs restore_record_enabled, and is 1 to 64 letters, digits, dots, colons, dashes or underscores."
  }
}

variable "test_plan_time" {
  description = "For the tests only: the moment a plan counts as made (RFC 3339). Empty = now."
  type        = string
  default     = ""
}

variable "permissions_boundary_arn" {
  description = "Upper limit (IAM permissions boundary) of every role this stack makes. Null = none. Once the roles carry one, keep it set: a plan with null would take it off again."
  type        = string
  default     = null

  validation {
    condition     = var.permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "Give the full ARN of a policy in the account that this stack is applied to, or leave it out."
  }
}
