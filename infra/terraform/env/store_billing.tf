# Store payments for the family plan (ADR-0041 D2, #620, #621, #685). Off until the store accounts exist.
# No value here is a secret and no Google or Apple key exists: Google recognises the task's own AWS role, and
# Apple signs what it sends.

variable "play_billing" {
  description = "Google Play payments, or null for off. Names from Google Cloud and Play Console; tfvars only. wif_provider must trust the role in the play_billing_role_arn output and nothing else. Production needs closed_exit."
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

  validation {
    condition     = var.play_billing == null || var.environment != "production" || var.closed_exit
    error_message = "In production Play payments go through the exit service, so they need closed_exit. Google must not trust the API's own role (#637)."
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
  # What it takes to ask Google about a purchase. It goes to the exit when that is on (closed_exit.tf), otherwise to the API.
  play_client_env = var.play_billing == null ? [] : [
    { name = "PLAY_PACKAGE_NAME", value = var.play_billing.package_name },
    { name = "PLAY_WIF_PROVIDER", value = var.play_billing.wif_provider },
    { name = "PLAY_SERVICE_ACCOUNT_EMAIL", value = var.play_billing.service_account_email },
  ]
  store_billing_env = concat(
    # Behind the closed exit the API needs only to know that Play is on, and for which app.
    var.closed_exit ? [for e in local.play_client_env : e if e.name == "PLAY_PACKAGE_NAME"] : local.play_client_env,
    var.play_billing == null ? [] : [
      { name = "PLAY_RTDN_AUDIENCE", value = var.play_billing.rtdn_audience },
      { name = "PLAY_RTDN_SERVICE_ACCOUNT_EMAIL", value = var.play_billing.rtdn_service_account_email },
    ],
    var.apple_iap == null ? [] : [
      { name = "APPLE_IAP_BUNDLE_ID", value = var.apple_iap.bundle_id },
      { name = "APPLE_IAP_APP_ID", value = var.apple_iap.app_id },
      { name = "APPLE_IAP_ALLOW_SANDBOX", value = tostring(var.apple_iap.allow_sandbox) },
    ],
  )
  # A task carries one role. Outside production Google recognises whichever the API has: staging's SMS and
  # WhatsApp role, or one of its own. In production it recognises the exit's (closed_exit.tf), never the API's e-mail role.
  existing_api_task_role_arn = local.staging_api_task_enabled ? aws_iam_role.staging_api_task[0].arn : local.production_api_task_role_arn
  billing_role_needed        = var.play_billing != null && !var.closed_exit && !local.staging_api_task_enabled && local.production_api_task_role_arn == null
  api_task_role_arn          = local.billing_role_needed ? aws_iam_role.api_billing[0].arn : local.existing_api_task_role_arn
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

output "play_billing_role_arn" {
  description = "The AWS role that the Google workload identity provider must trust, and no other. Null while Play is off."
  value       = var.play_billing == null ? null : var.closed_exit ? one(aws_iam_role.exit_task[*].arn) : local.api_task_role_arn
}
