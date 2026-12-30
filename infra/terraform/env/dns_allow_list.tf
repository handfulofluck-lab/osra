# --- Production: the only names a task can look up (ADR-0077 D1) --------------------------------------
# The API leaves the network through the NAT to push, billing and AWS, and those providers publish no fixed
# addresses a security group could name. So the VPC resolver answers for the names below and for nothing else.
#
# This does not stop a connection to a bare IP address on port 443. Ahmed accepts that only for the team's proof
# with synthetic text (#637, 7987766708), so the API stops at team_proof_ends_at unless closed_exit is on: then the
# tasks have no route to an address on the internet at all. Adding a name is a reviewed change, and a model
# provider's name never belongs here.

locals {
  dns_allow_list_enabled = var.environment == "production"
  dns_aws                = "${var.region}.amazonaws.com"
  dns_account            = try(tolist(var.allowed_account_ids)[0], "")

  # Moving this date needs a new ruling, so it is not a setting. production_guard.tf refuses a later plan.
  team_proof_ends_at = "2027-01-02T23:59:00+04:00"

  dns_allowed_names = concat(
    # Push (services/api/src/lib/push). Behind the closed exit only that service can connect to them.
    local.provider_hosts,
    # Mail, secrets, images and logs. Named one by one: a wildcard for the region would include Bedrock.
    [
      "email.${local.dns_aws}",
      "secretsmanager.${local.dns_aws}",
      "logs.${local.dns_aws}",
      "api.ecr.${local.dns_aws}",
      "${local.dns_account}.dkr.ecr.${local.dns_aws}",
      "prod-${var.region}-starport-layer-bucket.s3.${local.dns_aws}",
    ],
    [aws_db_instance.main.address, aws_elasticache_replication_group.main.primary_endpoint_address],
    local.ai_engine_enabled ? [
      "ai.${local.name_prefix}.internal",
      "${data.terraform_remote_state.base.outputs.ai_release_bucket}.s3.${local.dns_aws}",
    ] : [],
    var.closed_exit ? [local.exit_host] : [],
    var.restore_record_enabled ? ["${local.restore_record_bucket}.s3.${local.dns_aws}"] : [],
  )
}

resource "aws_route53_resolver_firewall_domain_list" "allowed" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name = "${local.name_prefix}-allowed"
  # AWS stores every name with a dot at the end. Written without it, each plan shows both lists as changed.
  domains = [for name in local.dns_allowed_names : "${name}."]
}

resource "aws_route53_resolver_firewall_domain_list" "everything" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name    = "${local.name_prefix}-everything"
  domains = ["*."]
}

resource "aws_route53_resolver_firewall_rule_group" "main" {
  count = local.dns_allow_list_enabled ? 1 : 0
  name  = "${local.name_prefix}-dns"
}

resource "aws_route53_resolver_firewall_rule" "allow" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name                    = "allow-listed"
  action                  = "ALLOW"
  priority                = 100
  firewall_rule_group_id  = aws_route53_resolver_firewall_rule_group.main[0].id
  firewall_domain_list_id = aws_route53_resolver_firewall_domain_list.allowed[0].id
  # An allowed name may point to its provider's own CDN name, which changes and is not listed.
  firewall_domain_redirection_action = "TRUST_REDIRECTION_DOMAIN"
}

resource "aws_route53_resolver_firewall_rule" "block" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name                    = "block-the-rest"
  action                  = "BLOCK"
  block_response          = "NXDOMAIN"
  priority                = 200
  firewall_rule_group_id  = aws_route53_resolver_firewall_rule_group.main[0].id
  firewall_domain_list_id = aws_route53_resolver_firewall_domain_list.everything[0].id
}

# The allow rule exists first, so the VPC never has a moment with only the block.
resource "aws_route53_resolver_firewall_rule_group_association" "main" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name                   = "${local.name_prefix}-dns"
  firewall_rule_group_id = aws_route53_resolver_firewall_rule_group.main[0].id
  vpc_id                 = aws_vpc.main.id
  priority               = 101

  depends_on = [aws_route53_resolver_firewall_rule.allow, aws_route53_resolver_firewall_rule.block]
}

# If the firewall itself cannot answer, the lookup fails. It never falls back to resolving everything.
resource "aws_route53_resolver_firewall_config" "main" {
  count = local.dns_allow_list_enabled ? 1 : 0

  resource_id        = aws_vpc.main.id
  firewall_fail_open = "DISABLED"
}

# --- A refused name is logged and rings --------------------------------------------------------------

resource "aws_cloudwatch_log_group" "dns" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name              = "/aws/vendedlogs/route53/${local.name_prefix}"
  retention_in_days = local.audit_retention
}

resource "aws_route53_resolver_query_log_config" "main" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name            = "${local.name_prefix}-dns"
  destination_arn = aws_cloudwatch_log_group.dns[0].arn
}

resource "aws_route53_resolver_query_log_config_association" "main" {
  count = local.dns_allow_list_enabled ? 1 : 0

  resolver_query_log_config_id = aws_route53_resolver_query_log_config.main[0].id
  resource_id                  = aws_vpc.main.id
}

resource "aws_cloudwatch_log_metric_filter" "dns_blocked" {
  count = local.dns_allow_list_enabled ? 1 : 0

  name           = "${local.name_prefix}-dns-blocked"
  log_group_name = aws_cloudwatch_log_group.dns[0].name
  pattern        = "{ $.firewall_rule_action = \"BLOCK\" }"

  metric_transformation {
    name      = "DnsBlocked"
    namespace = "OSRA/${local.name_prefix}"
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "dns_blocked" {
  count = local.dns_allow_list_enabled ? 1 : 0

  alarm_name          = "${local.name_prefix}-dns-blocked"
  alarm_description   = "A production task looked up a name that is not on the allow-list (env/dns_allow_list.tf): a missing entry, or code that calls somewhere it must not."
  namespace           = aws_cloudwatch_log_metric_filter.dns_blocked[0].metric_transformation[0].namespace
  metric_name         = aws_cloudwatch_log_metric_filter.dns_blocked[0].metric_transformation[0].name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# --- The team's proof ends by itself -----------------------------------------------------------------

resource "aws_appautoscaling_scheduled_action" "team_proof_ends" {
  count = local.dns_allow_list_enabled && var.api_service_enabled && !var.closed_exit ? 1 : 0

  name               = "${local.name_prefix}-team-proof-ends"
  service_namespace  = aws_appautoscaling_target.ecs[0].service_namespace
  resource_id        = aws_appautoscaling_target.ecs[0].resource_id
  scalable_dimension = aws_appautoscaling_target.ecs[0].scalable_dimension
  schedule           = "at(${trimsuffix(local.team_proof_ends_at, "+04:00")})"
  timezone           = "Asia/Dubai"

  scalable_target_action {
    min_capacity = 0
    max_capacity = 0
  }
}
