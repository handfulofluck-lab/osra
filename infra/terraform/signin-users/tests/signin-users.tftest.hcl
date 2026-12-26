# Plan-only checks with mock providers: no AWS credentials, nothing is created.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-central-1:000000000000:osra-access-alarms" }
  }
  mock_resource "aws_organizations_policy" {
    defaults = { id = "p-test1234" }
  }
}

mock_provider "aws" {
  alias           = "production"
  override_during = plan
}

# Imported resources cannot come from a mock provider.
override_resource {
  target = aws_iam_user.production
}
override_resource {
  target = aws_iam_user_policy_attachment.production_admin
}
override_resource {
  target = aws_iam_user_policy.production_require_mfa
}
override_resource {
  target = aws_iam_user.codex
}
override_resource {
  target = aws_iam_user_policy_attachment.codex_admin
}
override_resource {
  target = aws_iam_user_policy.codex_require_mfa
}
override_resource {
  target = aws_iam_user_policy.codex_no_live_account
}

variables {
  management_account_id = "000000000000"
  production_account_id = "111111111111"
}

run "limits_and_alarms" {
  command = plan

  assert {
    condition     = length(aws_organizations_policy.production_user_limits.content) < 5120
    error_message = "A service control policy is limited to 5,120 characters."
  }
  assert {
    condition     = aws_organizations_policy_attachment.production_user_limits.target_id == var.production_account_id
    error_message = "The limits belong on the production account."
  }
  assert {
    condition = alltrue([
      for s in jsondecode(aws_organizations_policy.production_user_limits.content).Statement :
      s.Effect == "Deny" && (s.Sid == "NothingWithoutSecondFactor" ? s.Condition.ArnEquals["aws:PrincipalArn"] : s.Resource) == "arn:aws:iam::111111111111:user/osra-claude-production"
    ])
    error_message = "Every statement must deny, and only for osra-claude-production."
  }
  assert {
    condition = alltrue([
      for policy in [aws_iam_user_policy.production_require_mfa.policy, aws_iam_user_policy.codex_require_mfa.policy] :
      jsondecode(policy).Statement[0].Effect == "Deny" && jsondecode(policy).Statement[0].Action == "*" && jsondecode(policy).Statement[0].Condition.BoolIfExists["aws:MultiFactorAuthPresent"] == "false"
    ])
    error_message = "Both users must be refused everything without a second factor."
  }
  assert {
    condition     = contains(jsondecode(aws_iam_user_policy.codex_no_live_account.policy).Statement[0].Resource, "arn:aws:iam::111111111111:role/*")
    error_message = "osra-codex-mcp must not assume a role in production."
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.user) == 7 && alltrue([for f in aws_cloudwatch_log_metric_filter.user : length(f.pattern) <= 1024])
    error_message = "Three users with a sign-in and a change alarm, one new-access alarm, and patterns AWS accepts."
  }
}
