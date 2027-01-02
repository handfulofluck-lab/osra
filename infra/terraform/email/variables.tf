variable "region" {
  description = "Region of the SES identity. It must match the region the API task runs in (staging: eu-north-1)."
  type        = string
  default     = "eu-north-1"
}

variable "environment" {
  description = "Names the API task role (osra-<environment>-api-task). Staging only: production's role and identity are in base/email.tf."
  type        = string
  default     = "staging"

  validation {
    condition     = var.environment == "staging"
    error_message = "This stack is staging's only. Production's e-mail is in base/email.tf."
  }
}

variable "domain" {
  description = "The sending domain. Its Route 53 zone must already exist in this account."
  type        = string
  default     = "osratech.com"
}

variable "permissions_boundary_arn" {
  description = "Upper limit of the role, as in base/ and env/. Set it once the role carries one; a plan without it would take it off."
  type        = string
  default     = null

  validation {
    condition     = var.permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "Give the full ARN of a policy in the account that this stack is applied to, or leave it out."
  }
}
