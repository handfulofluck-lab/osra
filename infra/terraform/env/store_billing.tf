# Store payments for the family plan (ADR-0041 D2, #620, #621, #685). Off until the store accounts exist.
# No value here is a secret and no Google or Apple key exists: Google recognises the task's own AWS role, and
# Apple signs what it sends.

variable "play_billing" {
  description = "Google Play payments, or null for off. Names from Google Cloud and Play Console; tfvars only. Not for production yet (production_guard.tf). wif_provider must trust the role in the api_task_role_arn output and nothing else."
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
  })
  default = null

  validation {
    condition     = var.apple_iap == null || can(regex("^[1-9][0-9]{5,14}$", var.apple_iap.app_id))
    error_message = "apple_iap.app_id must be the numeric Apple ID from App Store Connect."
  }
}

locals {
  store_billing_env = concat(
    var.play_billing == null ? [] : [
      { name = "PLAY_PACKAGE_NAME", value = var.play_billing.package_name },
      { name = "PLAY_WIF_PROVIDER", value = var.play_billing.wif_provider },
      { name = "PLAY_SERVICE_ACCOUNT_EMAIL", value = var.play_billing.service_account_email },
      { name = "PLAY_RTDN_AUDIENCE", value = var.play_billing.rtdn_audience },
      { name = "PLAY_RTDN_SERVICE_ACCOUNT_EMAIL", value = var.play_billing.rtdn_service_account_email },
    ],
    var.apple_iap == null ? [] : [
      { name = "APPLE_IAP_BUNDLE_ID", value = var.apple_iap.bundle_id },
      { name = "APPLE_IAP_APP_ID", value = var.apple_iap.app_id },
      { name = "APPLE_IAP_ALLOW_SANDBOX", value = tostring(var.apple_iap.allow_sandbox) },
    ],
  )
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
