# Mail to the access alarm topic of org-audit/, from the organisation trail's log group, which holds the events
# of every account. A renewal of a running session (grant_type refresh_token) is not a sign-in and does not
# alarm; a refused password or code does, because AWS logs it as ConsoleLogin.

data "aws_sns_topic" "access_alarms" {
  name = "osra-access-alarms"
}

locals {
  trail_log_group = "/osra/org-trail"
  watched_users   = toset(["osra-claude-mcp", local.codex_user, local.production_user])

  # An administrator could make itself a second way in that the limits on its own user do not cover.
  production_new_principals = {
    "${local.production_user}-new-access" = {
      pattern     = "{ ($.userIdentity.type = \"IAMUser\") && ($.userIdentity.userName = \"${local.production_user}\") && (($.eventName = \"CreateUser\") || ($.eventName = \"CreateRole\") || ($.eventName = \"UpdateAssumeRolePolicy\") || ($.eventName = \"CreateLoginProfile\") || ($.eventName = \"CreateAccessKey\") || ($.eventName = \"CreateOpenIDConnectProvider\") || ($.eventName = \"CreateSAMLProvider\")) }"
      description = "${local.production_user} created a user, role, password, key or trust in production. Expected only inside a reviewed plan."
    }
  }

  alarms = merge(local.production_new_principals, [
    for user in local.watched_users : {
      "${user}-sign-in" = {
        pattern     = "{ ($.userIdentity.type = \"IAMUser\") && ($.userIdentity.userName = \"${user}\") && (($.eventName = \"ConsoleLogin\") || ($.eventName = \"AuthorizeOAuth2Access\") || (($.eventName = \"CreateOAuth2Token\") && ($.additionalEventData.grant_type = \"authorization_code\"))) }"
        description = "${user} signed in, tried to, or connected an application. Expected only when Karim does it; otherwise switch the user off (signin-users/README.md)."
      }
      "${user}-changed" = {
        pattern     = "{ ($.eventSource = \"iam.amazonaws.com\") && ($.requestParameters.userName = \"${user}\") && (($.eventName = \"Create*\") || ($.eventName = \"Update*\") || ($.eventName = \"Delete*\") || ($.eventName = \"Put*\") || ($.eventName = \"Attach*\") || ($.eventName = \"Detach*\") || ($.eventName = \"Enable*\") || ($.eventName = \"Deactivate*\") || ($.eventName = \"Upload*\") || ($.eventName = \"Add*\") || ($.eventName = \"Remove*\")) }"
        description = "The password, second factor, keys or policies of ${user} changed, or someone tried to. Expected only during an announced change."
      }
    }
  ]...)
}

resource "aws_cloudwatch_log_metric_filter" "user" {
  for_each       = local.alarms
  name           = "osra-user-${each.key}"
  log_group_name = local.trail_log_group
  pattern        = each.value.pattern

  metric_transformation {
    name          = "User-${each.key}"
    namespace     = "OSRA/Access"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "user" {
  for_each            = local.alarms
  alarm_name          = "osra-user-${each.key}"
  alarm_description   = each.value.description
  namespace           = "OSRA/Access"
  metric_name         = "User-${each.key}"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [data.aws_sns_topic.access_alarms.arn]

  depends_on = [aws_cloudwatch_log_metric_filter.user]
}
