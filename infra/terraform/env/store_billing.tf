# Store payments for the family plan (ADR-0041 D2, #620, #621, #685). Off until the store accounts exist.
# No value here is a secret and no Google or Apple key exists: Google recognises the task's own AWS role, and
# Apple signs what it sends.

variable "play_billing" {
  description = "Google Play payments, or null for off. Names from Google Cloud and Play Console; tfvars only. Production needs closed_exit: there wif_provider must trust the role in the exit_task_role_arn output and nothing else, elsewhere the one in api_task_role_arn."
  type = object({
    package_name               = optional(string, "com.osratech.parent")
    wif_provider               = string
    service_account_email      = string
    rtdn_audience              = string
    rtdn_service_account_email = string
  })
  default = null

  validation {
    condition = var.play_billing == null || (
      can(regex("^projects/[0-9]+/locations/global/workloadIdentityPools/[a-z0-9-]+/providers/[a-z0-9-]+$", var.play_billing.wif_provider)) &&
      can(regex("^[a-z0-9-]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$", var.play_billing.service_account_email)) &&
      can(regex("^[a-z0-9-]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$", var.play_billing.rtdn_service_account_email)) &&
      can(regex("^https://", var.play_billing.rtdn_audience))
    )
    error_message = "play_billing needs a workload identity provider name, two service account addresses and an https audience."
  }
}

variable "apple_iap" {
  description = "App Store payments, or null for off. app_id is the Parent app's numeric Apple ID. allow_sandbox lets App Review and TestFlight buy without money."
  type = object({
    bundle_id     = optional(string, "com.osratech.parent")
    app_id        = string
    allow_sandbox = optional(bool, false)
    # The In-App Purchase key's two ids, for asking Apple again (#815). The key itself is a secret in base.
    key = optional(object({ key_id = string, issuer_id = string }))
  })
  default = null

  validation {
    condition     = var.apple_iap == null || can(regex("^[1-9][0-9]{5,14}$", var.apple_iap.app_id))
    error_message = "apple_iap.app_id must be the numeric Apple ID from App Store Connect."
  }

  validation {
    condition     = try(var.apple_iap.key, null) == null || var.closed_exit
    error_message = "apple_iap.key belongs to the closed exit only: it opens live App Store purchases (#815)."
  }
}

locals {
  store_billing_env = concat(
    var.play_billing == null ? [] : [
      { name = "PLAY_PACKAGE_NAME", value = var.play_billing.package_name },
    ],
    # The sign-in to Google belongs to whichever service asks: the exit when it is on (closed_exit.tf).
    var.closed_exit ? [] : local.play_access_env,
    var.play_billing == null ? [] : [
      { name = "PLAY_RTDN_AUDIENCE", value = var.play_billing.rtdn_audience },
      { name = "PLAY_RTDN_SERVICE_ACCOUNT_EMAIL", value = var.play_billing.rtdn_service_account_email },
    ],
    local.apple_app_env,
  )
  play_access_env = var.play_billing == null ? [] : [
    { name = "PLAY_WIF_PROVIDER", value = var.play_billing.wif_provider },
    { name = "PLAY_SERVICE_ACCOUNT_EMAIL", value = var.play_billing.service_account_email },
  ]
  apple_app_env = var.apple_iap == null ? [] : [
    { name = "APPLE_IAP_BUNDLE_ID", value = var.apple_iap.bundle_id },
    { name = "APPLE_IAP_APP_ID", value = var.apple_iap.app_id },
    { name = "APPLE_IAP_ALLOW_SANDBOX", value = tostring(var.apple_iap.allow_sandbox) },
  ]
  # A task carries one role, so Google recognises staging's SMS and WhatsApp role when there is one. Production's
  # e-mail role is never trusted for Play: there the exit service asks Google (#637), see production_guard.tf.
  billing_role_needed = var.play_billing != null && var.environment != "production" && !local.staging_api_task_enabled
  api_task_role_arn = (
    local.staging_api_task_enabled ? aws_iam_role.staging_api_task[0].arn :
    local.billing_role_needed ? aws_iam_role.api_billing[0].arn : local.production_api_task_role_arn
  )
}

# An identity with no AWS permission at all, for a stack without another role: Google recognises the API by it.
resource "aws_iam_role" "api_billing" {
  count = local.billing_role_needed ? 1 : 0

  name = "${local.name_prefix}-api-billing"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.staging_api_account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.region}:${local.staging_api_account_id}:*" }
      }
    }]
  })
}

output "api_task_role_arn" {
  description = "The API task's AWS role, which the Google workload identity provider must trust. Null while none is needed."
  value       = local.api_task_role_arn
}

# #815: one `billing.recheck` line per run says how many purchases the store's answer repaired and how many stay
# unresolved. Counters only; an alarm needs an agreed number.
resource "aws_cloudwatch_log_metric_filter" "billing_recheck" {
  for_each = var.alarms_enabled && (var.play_billing != null || var.apple_iap != null) ? { repaired = "BillingRecheckRepaired", unresolved = "BillingRecheckUnresolved" } : {}

  name           = "${local.name_prefix}-billing-recheck-${each.key}"
  log_group_name = data.terraform_remote_state.base.outputs.log_group_name
  pattern        = "{ $.event = \"billing.recheck\" }"

  metric_transformation {
    name      = each.value
    namespace = "OSRA/${local.name_prefix}"
    value     = "$.${each.key}"
  }
}

# --- The exit asks the stores for production's API (#637, #815) -----------------------------------------

locals {
  exit_asks_google = var.closed_exit && var.play_billing != null
  exit_asks_apple  = var.closed_exit && try(var.apple_iap.key, null) != null

  exit_store_env = concat(
    local.exit_asks_google ? concat([{ name = "PLAY_PACKAGE_NAME", value = var.play_billing.package_name }], local.play_access_env) : [],
    local.exit_asks_apple ? concat(local.apple_app_env, [
      { name = "APPLE_IAP_KEY_ID", value = var.apple_iap.key.key_id },
      { name = "APPLE_IAP_ISSUER_ID", value = var.apple_iap.key.issuer_id },
    ]) : [],
  )
  exit_store_secrets = local.exit_asks_apple ? [
    { name = "APPLE_IAP_KEY_P8", valueFrom = data.terraform_remote_state.base.outputs.apple_iap_key_secret_arn },
  ] : []

  # www.googleapis.com publishes the keys that prove a notice is Google's.
  store_hosts = concat(
    local.exit_asks_google ? ["sts.googleapis.com", "iamcredentials.googleapis.com", "androidpublisher.googleapis.com", "www.googleapis.com"] : [],
    local.exit_asks_apple ? ["api.storekit.apple.com"] : [],
    local.exit_asks_apple && try(var.apple_iap.allow_sandbox, false) ? ["api.storekit-sandbox.apple.com"] : [],
  )
}

# An identity with no AWS permission at all. Google recognises the exit by it, and the API cannot use it.
resource "aws_iam_role" "exit_billing" {
  count = local.exit_asks_google ? 1 : 0

  name               = "${local.exit_name}-billing"
  assume_role_policy = local.ai_engine_trust
}

output "exit_task_role_arn" {
  description = "The exit's AWS role, which production's Google workload identity provider must trust. Null while the exit does not ask Google."
  value       = one(aws_iam_role.exit_billing[*].arn)
}

resource "aws_cloudwatch_log_metric_filter" "exit_store" {
  for_each = local.exit_asks_google || local.exit_asks_apple ? {
    failed = { metric = "StoreQuestionsFailed", pattern = "{ $.event = \"store\" && $.decision = \"failed\" }" }
    volume = { metric = "StoreQuestions", pattern = "{ $.event = \"store\" && $.decision != \"refused\" }" }
  } : {}

  name           = "${local.exit_name}-store-${each.key}"
  log_group_name = aws_cloudwatch_log_group.exit[0].name
  pattern        = each.value.pattern

  metric_transformation {
    name      = each.value.metric
    namespace = "OSRA/${local.name_prefix}"
    value     = "1"
  }
}

# Nothing is held back, as for the pushes. The re-check alone may ask 100 times in one run (#815), and each may be
# followed by a confirmation, so the short alarm starts above that. A refused question rings the exit's own alarm.
resource "aws_cloudwatch_metric_alarm" "exit_store" {
  for_each = local.exit_asks_google || local.exit_asks_apple ? {
    failed       = { filter = "failed", period = 300, threshold = 5, text = "Google or Apple did not answer more than 5 store questions in 5 minutes. Plans stay as they are; new purchases wait." }
    volume-burst = { filter = "volume", period = 300, threshold = 250, text = "More than 250 store questions left in 5 minutes. Compare with the API's own billing lines: if they do not match, treat the API as taken over." }
    volume-hour  = { filter = "volume", period = 3600, threshold = 500, text = "More than 500 store questions left in an hour. Compare with the API's own billing lines: if they do not match, treat the API as taken over." }
  } : {}

  alarm_name          = "${local.exit_name}-store-${each.key}"
  alarm_description   = each.value.text
  namespace           = aws_cloudwatch_log_metric_filter.exit_store[each.value.filter].metric_transformation[0].namespace
  metric_name         = aws_cloudwatch_log_metric_filter.exit_store[each.value.filter].metric_transformation[0].name
  statistic           = "Sum"
  period              = each.value.period
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}
