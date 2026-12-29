# Outbound e-mail for production (Karim, 23 Dec 2026: prepare the live server). The API sends sign-up
# confirmations, password resets, invites and deletion notices as <domain> through Amazon SES; the sender
# is services/api/src/lib/email. It sits in base because an identity that is destroyed and recreated loses
# its DKIM keys and its sending reputation.
#
# Production only. Staging's identity lives in the management account and region of its own (#584).
#
# The parent zone (osratech.com) is in the management account, so the three DKIM records cannot be created
# here: `email_dkim_records` prints them for that one-off step (README "E-mail"). The bounce subdomain sits in
# the zone this stack owns, so SPF needs nothing outside this account.

resource "aws_sesv2_email_identity" "domain" {
  count = local.email_enabled ? 1 : 0

  email_identity = var.email_domain

  dkim_signing_attributes {
    next_signing_key_length = "RSA_2048_BIT"
  }

  lifecycle {
    prevent_destroy = true

    precondition {
      condition     = local.email_mail_from != "" && endswith(local.email_mail_from, ".${var.email_domain}")
      error_message = "email_domain needs hosted_zone_name to be a subdomain of it (for example osratech.com and api.osratech.com): SES only accepts a bounce address under the sending domain."
    }
  }
}

# Bounces go to bounce.<api zone>, a subdomain of the From domain, so SPF aligns and DMARC passes.
# USE_DEFAULT_VALUE: if the MX record ever breaks, SES falls back to its own domain instead of refusing to send.
resource "aws_sesv2_email_identity_mail_from_attributes" "domain" {
  count = local.email_enabled ? 1 : 0

  email_identity         = aws_sesv2_email_identity.domain[0].email_identity
  mail_from_domain       = local.email_mail_from
  behavior_on_mx_failure = "USE_DEFAULT_VALUE"

  # SES checks the MX as soon as this is set, so the records go in first.
  depends_on = [aws_route53_record.email_mail_from_mx, aws_route53_record.email_mail_from_spf]
}

resource "aws_route53_record" "email_mail_from_mx" {
  count = local.email_enabled ? 1 : 0

  zone_id = local.hosted_zone_id
  name    = local.email_mail_from
  type    = "MX"
  ttl     = 1800
  records = ["10 feedback-smtp.${var.region}.amazonses.com"]
}

resource "aws_route53_record" "email_mail_from_spf" {
  count = local.email_enabled ? 1 : 0

  zone_id = local.hosted_zone_id
  name    = local.email_mail_from
  type    = "TXT"
  ttl     = 1800
  records = ["v=spf1 include:amazonses.com ~all"]
}

# An address that bounced or complained is never mailed again. AWS asks for this before it lifts the
# sandbox, and repeated bounces are what gets an account's sending paused.
resource "aws_sesv2_account_suppression_attributes" "main" {
  count = local.email_enabled ? 1 : 0

  suppressed_reasons = ["BOUNCE", "COMPLAINT"]
}

# --- The API task role: send as this domain (and write the restore record, restore_record.tf) -----
# Production's API had no AWS permission at all until now. scripts/check-production-taskdef.mjs accepts this
# role by name and no other.

resource "aws_iam_role" "api_task" {
  count = local.email_enabled ? 1 : 0

  name                 = "${local.name_prefix}-api-task"
  permissions_boundary = var.permissions_boundary_arn
  description          = "Runtime role of the OSRA API task: send e-mail as ${var.email_domain} through SES${local.restore_record_enabled ? ", and write the restore record" : ", nothing else"}."
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      # Only ECS tasks of this account and region can assume it (confused-deputy guard).
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.email_account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.region}:${local.email_account_id}:*" }
      }
    }]
  })

  tags = {
    Name = "${local.name_prefix}-api-task"
  }
}

resource "aws_iam_role_policy" "api_task_send_email" {
  count = local.email_enabled ? 1 : 0

  name = "SendEmailAsDomain"
  role = aws_iam_role.api_task[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "SendEmailAsDomain"
      Effect   = "Allow"
      Action   = ["ses:SendEmail"]
      Resource = ["arn:aws:ses:${var.region}:${local.email_account_id}:identity/${var.email_domain}"]
      # The From address must be on this domain, so a bug cannot send as somebody else's address.
      Condition = {
        StringLike = { "ses:FromAddress" = "*@${var.email_domain}" }
      }
    }]
  })
}
