# Local Phase 1 preparation (#893), pending independent review and private operating prerequisites.
#
# OFF by default. Nothing of the Mac agent exists in any account (read on 26 Dec 2026): no user, role, function, alarm or
# policy, and the live policy osra-agent-cannot-erase-evidence has its eight statements without the Mac deadline. With the
# switch off this stack describes exactly that. Turning it on is a reviewed change of its own with Karim's yes.
variable "mac_agent_enabled" {
  description = "Create the separate Mac agent user with its deadline, expiry job and limits. Needs the owner's approval."
  type        = bool
  default     = false
  nullable    = false
}

variable "mac_access_expires_at" {
  description = "Fixed ISO authorization deadline set only by the owner's approved MFA session; rotation never changes it."
  type        = string
  default     = null

  validation {
    condition     = !var.mac_agent_enabled || can(formatdate("YYYY-MM-DD'T'hh:mm:ssZ", var.mac_access_expires_at))
    error_message = "Supply the privately approved fixed ISO authorization deadline."
  }
}

resource "aws_iam_user" "codex_mac" {
  count = var.mac_agent_enabled ? 1 : 0

  name                 = "osra-codex-mac"
  permissions_boundary = aws_iam_policy.role_boundary.arn
  force_destroy        = false
  tags                 = { "osra:access-expires-at" = var.mac_access_expires_at }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_cloudwatch_log_metric_filter" "agent_key_unexpected_source_by_user" {
  for_each       = local.agents_told_apart
  name           = "osra-agent-key-unexpected-source-${each.key}"
  log_group_name = aws_cloudwatch_log_group.trail.name
  pattern        = "{ ${local.agent_principal_clauses[each.key]} && ${local.agent_ip_clauses_by_user[each.key]} }"

  metric_transformation {
    name          = "AgentKeyUnexpectedSource-${each.key}"
    namespace     = "OSRA/Access"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "agent_key_unexpected_source_by_user" {
  for_each            = local.agents_told_apart
  alarm_name          = "osra-agent-key-unexpected-source-${each.key}"
  alarm_description   = "${each.key} or its SourceIdentity-attributed session was used outside its trusted prefixes; the legacy umbrella remains."
  namespace           = "OSRA/Access"
  metric_name         = "AgentKeyUnexpectedSource-${each.key}"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.access_alarms.arn]
}

# The entry role is not owned by this stack. These statements must be merged into its reviewed current
# trust under the owner's MFA session; emitting them must not replace unseen non-agent trust statements.
# Review both the explicit Deny and Allow against the approved current trust before installation.
locals {
  production_entry_agent_trust_statements = [
    {
      Sid       = "AgentSourceIdentityRequired"
      Effect    = "Deny"
      Principal = { AWS = [local.agent_user_arns["osra-codex-mac"]] }
      Action    = ["sts:AssumeRole", "sts:SetSourceIdentity"]
      Condition = { StringNotEquals = { "sts:SourceIdentity" = "$${aws:username}" } }
    },
    {
      Sid       = "AgentSourceIdentity"
      Effect    = "Allow"
      Principal = { AWS = [local.agent_user_arns["osra-codex-mac"]] }
      Action    = ["sts:AssumeRole", "sts:SetSourceIdentity"]
      Condition = { StringEquals = { "sts:SourceIdentity" = "$${aws:username}" } }
    },
  ]
}

output "production_entry_agent_trust_additions" {
  description = "Review/merge these statements with the actual production entry role trust before agent use; not an applied trust policy."
  value       = var.mac_agent_enabled ? jsonencode({ Version = "2012-10-17", Statement = local.production_entry_agent_trust_statements }) : null
  sensitive   = true
}
