# signin-users

Two AWS users that stay signed in for up to 90 days through AWS Sign-In: `osra-claude-production` (production)
and `osra-codex-mcp` (management account, where staging runs). `main.tf` explains the limits, `alarms.tf` the mails.

**Rules**

- No access key, ever. Password and authenticator are set by Karim in the AWS console and go nowhere else.
- Reading is the normal use of the production user. A change to the live system still needs its reviewed plan
  with the exact hash and Karim's go.
- Changing a policy or the password of a user ends its session, and Karim has to sign in again.

**Plan** (management account, the deployer profile)

    terraform -chdir=infra/terraform/signin-users init -backend-config=../backend/signin-users.hcl
    terraform -chdir=infra/terraform/signin-users plan -var-file=signin-users.tfvars -out=signin-users.tfplan

The first plan shows 7 imports, no change to either user, one service control policy with its attachment, and
7 metric filters with 7 alarms (sign-in and change for each user, plus new access made by the production user).

**Switch a user off at once**

1. `aws iam attach-user-policy --user-name <user> --policy-arn arn:aws:iam::aws:policy/AWSDenyAll`
   stops every call, including those with a token already issued.
2. `aws signin list-sessions` and `batch-revoke-sessions` end its sessions; `aws iam delete-login-profile`
   removes the password.
