locals {
  # Every resource name starts with this so the AWS console and bills are readable.
  name_prefix = "${var.project}-${var.environment}"

  tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
    ADR         = "0028"
  }

  # A domain with no supplied ARN means this stack owns the certificate and its DNS validation.
  create_certificate = var.domain_name != "" && var.certificate_arn == ""

  # The effective ARN env reads. A supplied ARN wins; otherwise the one created here, or empty.
  certificate_arn = var.certificate_arn != "" ? var.certificate_arn : (
    local.create_certificate ? aws_acm_certificate.api[0].arn : ""
  )

  # The zone the certificate validates in and env's alias record goes into: created here in production,
  # looked up in staging, absent in non-release mode.
  hosted_zone_id = var.create_hosted_zone ? aws_route53_zone.api[0].zone_id : (
    var.hosted_zone_name != "" ? data.aws_route53_zone.main[0].zone_id : ""
  )

  # Production's e-mail (email.tf). The bounce domain sits in the zone this stack owns.
  email_enabled    = var.environment == "production" && var.email_domain != ""
  email_mail_from  = var.hosted_zone_name != "" ? "bounce.${var.hosted_zone_name}" : ""
  email_account_id = try(tolist(var.allowed_account_ids)[0], "")
}
