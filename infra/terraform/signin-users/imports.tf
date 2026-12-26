# Both users were created by hand on 26 Dec 2026, without a password. These blocks bring them under this root;
# the first plan must show imports and no change to a user or its policies.

import {
  to = aws_iam_user.production
  id = "osra-claude-production"
}

import {
  to = aws_iam_user_policy_attachment.production_admin
  id = "osra-claude-production/arn:aws:iam::aws:policy/AdministratorAccess"
}

import {
  to = aws_iam_user_policy.production_require_mfa
  id = "osra-claude-production:osra-require-mfa"
}

import {
  to = aws_iam_user.codex
  id = "osra-codex-mcp"
}

import {
  to = aws_iam_user_policy_attachment.codex_admin
  id = "osra-codex-mcp/arn:aws:iam::aws:policy/AdministratorAccess"
}

import {
  to = aws_iam_user_policy.codex_require_mfa
  id = "osra-codex-mcp:osra-require-mfa"
}

import {
  to = aws_iam_user_policy.codex_no_live_account
  id = "osra-codex-mcp:osra-no-live-account"
}
