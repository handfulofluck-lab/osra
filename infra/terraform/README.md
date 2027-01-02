# OSRA infrastructure — staging in Stockholm (`eu-north-1`), production in Frankfurt (`eu-central-1`)

The same `base/` and `env/` stacks serve both environments; every production setting is a variable whose
default is staging's value. Production specifics are in **Production** below (#714).

Terraform for the staging deployment of the API service, one independent regional stack as
[ADR-0028](../../docs/adr/0028-hosting-regions-and-scaling.md) requires. The stack moved from the UAE
(`me-central-1`) to Stockholm on 2026-10-22 because that region is damaged
([ADR-0030](../../docs/adr/0030-regions-after-uae-outage.md)); production's first region is Frankfurt
(`eu-central-1`), not this directory.

**Scope:** `services/api` only. The parent app, child agents and the AI engine are not in these
stacks. They do include ElastiCache because the API fail-closes parent sessions when the cache is
unreachable (`services/api/src/lib/sessions.ts:139-145`).

`terraform apply` is **not** run by CI. CI (and agents) may run `fmt`, `validate` and `plan`;
creating or changing infrastructure is a human step.

## Two stacks, because `up`/`down` must be routine

Staging is applied before a release-signed run and destroyed after it. With one stack, `destroy`
would put the Secrets Manager entries into the deletion-recovery window (so the next `apply` fails
on the same names) and would throw away the validated ACM certificate (so it would need
re-validating every session). The split keeps the cheap, harmful-to-destroy resources out of the
teardown path.

| Stack | Lifetime | Contains |
|---|---|---|
| `base/` | created once, effectively never destroyed | ECR repository + lifecycle policy; the five Secrets Manager entries (and the `JWT_SECRET` / `VAULT_KEY` / demo-password values; the FCM service account holds no value in Terraform); the ACM certificate and its Route 53 validation records; the ECS task execution role and its policies; the CloudWatch log group |
| `env/` | created and destroyed per session | VPC, subnets, IGW, NAT, route tables, security groups; ALB, listeners, target group; the Route 53 alias record for the API hostname (release mode); ECS cluster, service, task definition and autoscaling; RDS; ElastiCache; the per-session `DATABASE_URL` secret version |

`env/` reads `base/` through a `terraform_remote_state` data source (`env/remote_state.tf`), so
**base must be applied before env can even plan**. `env/` never creates a `base/` resource.

The S3 state bucket itself is created and hardened outside Terraform (versioned, SSE-S3, public
access blocked) and is not managed here.

## State

Both stacks use `osra-terraform-state-<account-id>-eu-north-1`, in the stack's own region (`eu-north-1`
since the move to Stockholm on 2026-10-22, ADR-0030), encrypted, versioned, with native S3 locking
(`use_lockfile = true`, Terraform >= 1.10). There is no DynamoDB table. The previous bucket,
`osra-terraform-state-<account-id>-me-central-1`, still exists; it belongs to the UAE base stack and is
deleted with it, not reused.

| Stack | Key |
|---|---|
| `base/` | `staging/base/terraform.tfstate` |
| `env/` | `staging/env/terraform.tfstate` |

### Moving from `me-central-1` (one-off, 2026-10-22)

The region moved because AWS's UAE region lost an availability zone and refuses image pushes (ADR-0030).
Four steps, **in this order** — the order is the part that fails if it is guessed:

1. **Destroy the `me-central-1` base**, from a checkout whose backend and tfvars still say `me-central-1`
   (`git` at `a9cf888` or earlier, or a worktree created before this change). After the move, `main`'s
   backend points at the Stockholm bucket, so a destroy run from it would look for the regional resources in
   `eu-north-1`, find none, drop them from state and leave them running — while still deleting the global IAM
   ones.
2. **Delete the hand-made empty repository** `osra-staging/api` in `eu-north-1`, so `base` can create its own
   with the 14-day untagged-image lifecycle policy.
3. **Merge the region change, then `plan` base** from a worktree whose backend is the Stockholm bucket.
4. **Apply base**, then set the Actions variable `AWS_ECR_REPOSITORY` to the new `ecr_repository_url` output.

Why the destroy comes first: `base` creates two IAM roles (`osra-staging-ecs-execution`,
`osra-staging-publish`) and the `token.actions.githubusercontent.com` OIDC provider, all of which are
**account-global** and already owned by the UAE stack. A base apply in `eu-north-1` while those exist fails
partway with `EntityAlreadyExists`, and with the leftover repository, `RepositoryAlreadyExistsException`.
`terraform plan` reports a clean apply in both cases; only the apply fails.

Do not edit state by hand; use `terraform state ...`. `down.sh` only touches `env/`.

## Layout

| File | Contents |
|---|---|
| `up.sh` | base apply → env apply (no service) → migrate + seed → env apply (service) → prints the API URL, start time and cost; on a re-run in the same session it applies only the task definition first, then migrates + seeds, then applies fully |
| `down.sh` | env destroy only; prints elapsed time and estimated spend |
| `base/versions.tf` | Terraform/provider constraints and the base backend |
| `base/ecr.tf` | ECR repository and the 14-day untagged-image lifecycle policy |
| `base/oidc.tf` | GitHub OIDC provider and the `osra-staging-publish` role that pushes the API image |
| `base/secrets.tf` | Five secret containers; `JWT_SECRET`, `VAULT_KEY` and demo-password values. The FCM service account's value is written out of band (`Turning push on` below) |
| `base/acm.tf` | Optional ACM certificate, DNS validation records and validation; the Route 53 zone lookup |
| `base/iam.tf` | ECS task execution role, managed attachment, read-the-secrets policy |
| `base/logs.tf` | CloudWatch log group `/ecs/osra-staging-api` |
| `base/outputs.tf` | ECR URL, publish role ARN, secret ARNs, execution role, certificate ARN, `domain_name`, `hosted_zone_id`, log group |
| `env/versions.tf` | Terraform/provider constraints and the env backend |
| `env/remote_state.tf` | Reads `base/`'s outputs |
| `env/network.tf` | VPC, subnets, IGW, single NAT, route tables, security groups |
| `env/rds.tf` | PostgreSQL 16, `db.t4g.micro`, single-AZ by default, encrypted, no automated backups |
| `env/elasticache.tf` | One cache node (see *Cache engine* below) |
| `env/ecs.tf` | Cluster, task definition, ALB/listeners (with the cleartext precondition), service, autoscaling |
| `env/dns.tf` | Route 53 alias from the API hostname to this session's ALB (release mode only) |
| `env/secrets.tf` | Per-session `DATABASE_URL` version (RDS endpoint + password) |
| `env/outputs.tf` | ALB DNS, `api_url`, cluster/service, seed-task inputs, RDS/cache hosts |
| `*/terraform.tfvars.example` | Every value a human supplies (staging) |
| `*/production.tfvars.example` | Every production value (#714); copy to the gitignored `production.tfvars` |
| `backend/*.hcl` | Backend settings per environment and stack; `production-*.hcl` is gitignored, built from its `.example` |
| `bootstrap-state/` | Production's state bucket, created once with local state |
| `base/budget.tf` | Production's monthly AWS Budget (off in staging) |
| `env/waf.tf` | WAFv2 web ACL on the ALB (production) |
| `env/alarms.tf` | SNS alarm topic and ALB/ECS/RDS alarms (production) |
| `env/retention_alarms.tf` | alarms when the nightly deletion job fails or has not completed for 27 hours (production) |
| `env/help_request_alarms.tf` | alarms when the 30-day clean-up of "Ask for help" messages fails once or has not completed for an hour (production) |
| `*/tests/*.tftest.hcl` | `terraform test` checks against a mocked provider; CI runs them |

## Prerequisites

- Terraform >= 1.10 (validated and planned with 1.16.6).
- AWS CLI v2 and any credential source for the staging account. **No profile name is committed**;
  the scripts default to `AWS_PROFILE=osra-staging` and `AWS_REGION=eu-north-1` if unset.
- Docker with `buildx` and ARM64 emulation only for the local publish fallback; the workflow builds on
  GitHub's arm64 runner (`Publishing the image` below).
- A Route 53 hosted zone if release mode should create the certificate and publish the API record.

```bash
# Run from the repository root.
cp infra/terraform/base/terraform.tfvars.example infra/terraform/base/terraform.tfvars
cp infra/terraform/env/terraform.tfvars.example  infra/terraform/env/terraform.tfvars
export AWS_PROFILE=osra-staging
export AWS_REGION=eu-north-1
```

Both `terraform.tfvars` files are gitignored. **The examples use `<account-id>` placeholders, never the
real account — and so does the prose in this file and in `CHANGELOG.d/`.** The exceptions are the bucket
names in the `backend` blocks (`base/versions.tf`, `env/versions.tf`) and in `env/remote_state.tf`, which
must be literal or Terraform cannot find the state; that is configuration, not an example, and a redacted
bucket name there is a broken command rather than a private one. `docs/QA/DISCUSSION-LOG.md` is an
append-only record and keeps whatever it recorded.

**`base/terraform.tfvars` must carry the real values, not the example's blanks.** Base state is shared in
S3, and most of `base` is `count`-gated on those variables — `github_repo`, `github_owner_id`,
`github_repo_id`, `domain_name`. Applied from a clone where they are empty, the counts evaluate to zero
and the apply **destroys** the API certificate, the GitHub OIDC provider and the `osra-staging-publish`
role. It looks exactly like a first-time apply, which is how it went unnoticed on 2026-10-23 (issue
#337). Two consequences you will meet:

- `up.sh` **refuses** to run without that file, and says why. That refusal is the guard doing its job,
  not a broken script: create the file from the example and fill in the values.
- If you see Terraform error `Instance cannot be destroyed` on the certificate, the OIDC provider or the
  publish role, `prevent_destroy` has caught the same accident one step later — the values in your
  tfvars are empty or different from the applied state. Fix the values rather than removing the
  lifecycle block.

## Everyday use: `up.sh` / `down.sh`

```bash
node scripts/check-staging-prereqs.mjs   # before a session: is this clone able to run one?
./infra/terraform/up.sh      # base (no-op) → env → migrate + seed → API service → URL, start time, cost
./infra/terraform/down.sh    # env only → elapsed time and estimated spend
```

**Run the prerequisite check first** (issue #337). It answers, in one command and before anything
spends: is `base/terraform.tfvars` present (its absence makes a base apply *destroy* the certificate,
the OIDC provider and the publish role), is the publish role resolvable (otherwise an image publish
fails later with an OIDC error that names GitHub), and does `env/api_image` name a tag that is actually
in ECR. Exit 1 lists the problems; exit 2 means the environment could not be asked — no `aws` CLI or no
usable credentials — which is not the same as a finding.

`up.sh` is idempotent: base is applied first and changes nothing when it is already current. A fresh
session applies `env` **twice** — the first pass builds the network, database and cache but not the
ECS service, the seed runs against the migrated schema, then the second pass creates the service.
That order is not cosmetic: the API exits at boot when the Prisma client and the database disagree,
and Terraform waits for a new ECS service to become stable, so applying the service before the seed
would fail after ~20 minutes.

A re-run in the same session follows the same shape with one difference: the service already exists,
so the first apply is `-target=aws_ecs_task_definition.api` — it registers the new revision (a new
image sha, a changed environment or secret list) without touching the running service, the seed and
migration then run against that revision, and the final apply rolls the service onto it. `terraform`
prints a warning that a `-target` apply is not a complete run; that warning is expected here, because
moving the service before the migration is exactly what must not happen. The service has
`wait_for_steady_state = true`, so the final apply fails loudly if the tasks do not come up instead of
printing a URL for a crash-looping deployment.

Extra arguments (for example `-auto-approve`) are passed to the applies; a `-var-file` path would
have to be valid in both stacks, so prefer each stack's own `terraform.tfvars`.

### Staging email (Play decision 11 A)

The always-on `email/` stack holds staging's SES identity, DKIM records and the API task role `osra-staging-api-task`;
see `email/README.md`. `env/` only looks that role up, so `email/` must be applied before a session with text messages
or WhatsApp. Production has its own identity in `base/email.tf` ("E-mail" below).

### Turning push on (roadmap 1.5)

The FCM service account is the one credential Terraform creates a container for and never fills. Three steps, in
order, and step 2 must come before step 3:

```bash
# 1. The container's ARN (no secret value is returned by this).
ARN=$(terraform -chdir=infra/terraform/base output -raw fcm_service_account_secret_arn)

# 2. The value, from a path outside every checkout. Never echo or print it, and never paste it into a log.
aws secretsmanager put-secret-value --region eu-north-1 --secret-id "$ARN"   --secret-string file://<path outside every checkout>/fcm-service-account.json

# 3. Turn the mapping on. It is an environment variable, not `-var`: up.sh forwards "$@" to every stack,
#    and base does not declare push_enabled, so `-var` would fail on the base apply.
TF_VAR_push_enabled=true ./infra/terraform/up.sh
```

Why the flag exists at all: **ECS cannot resolve a secret with no version**, so mapping it before step 2 would fail
the task at start with `ResourceInitializationError` and break every session in between. With the flag off, the API's
`loadServiceAccountFromEnv` returns `null` (`services/api/src/lib/push/fcm.ts:55`) — "flag off" and "push off" mean
the same thing.

**APNs (iPhone push, #695)** follows the same three steps with its own container and flag. The `.p8` file lives
only on the machine Apple's key was downloaded to; write it from there, never through chat, the repo or a log:

```bash
ARN=$(terraform -chdir=infra/terraform/base output -raw apns_key_p8_secret_arn)
aws secretsmanager put-secret-value --region <region> --secret-id "$ARN" --secret-string file://<path outside every checkout>/AuthKey.p8
# then, with apns_key_id and apns_team_id in the stack's tfvars (never in the repo):
TF_VAR_apns_enabled=true ./infra/terraform/up.sh
```

The task always uses the production APNs endpoint (`APNS_ENV=production`): TestFlight and store builds register
production tokens. One key serves both endpoints, so staging and production use the same `.p8`.

**If `base` is ever destroyed, the value goes with it** (`recovery_window_in_days = 0`, so the name is reusable at
once). Repeat step 2 after a rebuild; the container comes back, the value does not.

### Two traps that cost a real session time on 2026-10-23

**1. `-auto-approve` is mandatory when nothing is on stdin.** `up.sh` forwards its arguments to every
apply, and without this flag Terraform asks for confirmation. In a non-interactive shell (an agent, a
scheduled task, `bash up.sh < /dev/null`) the prompt gets `EOF` and the run aborts with
`error asking for approval: EOF` **before creating anything** — a 39-resource plan, zero resources
applied. Nothing is left half-built, but the message does not say the flag was missing. Use
`up.sh -auto-approve` / `down.sh -auto-approve`.

**2. In release mode, leave `allowed_cidrs` at its default `["0.0.0.0/0"]`.** Narrowing is only
required in non-release mode (see "Non-release mode requires a narrowed `allowed_cidrs`" below). If you
do narrow it, first check that your connection has **one** stable public address: on 2026-10-23 the
maintainer's connection left from several different addresses, varying per connection, so a `/32` pin
passed some requests and timed out on others. The symptom is `curl: (28)` / `000` on some requests and
not on others, which reads like a network fault. Check before planning:

```bash
for i in $(seq 10); do curl -s https://api.ipify.org; echo; done | sort -u
# one line  → pinning is safe: allowed_cidrs = ["203.0.113.7/32"]  (documentation range shown)
# many lines → do not pin; keep the default ["0.0.0.0/0"] in release mode
```

What the 2026-10-23 session got wrong first, recorded so the next reader skips it: the cause looked
like "the deny is per-source rather than per-target", because `Test-NetConnection` succeeded on one ALB
node and failed on the other. A security group applies the same rule on both nodes. What varied was the
**source address of each new connection**, so some matched the `/32` and some did not, and which node
answered was coincidence.

Ruling out the real suspects takes three reads, all cheap, and all were fine on 2026-10-23 when the pin
was the cause: `aws route53 test-dns-answer` (DNS answered `NOERROR` with both ALB addresses),
`aws elbv2 describe-load-balancers` (`internet-facing`), and the two public subnets' route tables
(`0.0.0.0/0 → igw-…`). Widening or removing the pin is one `terraform apply` of `env`, not a rebuild.

Neither script ever runs `apply` or `destroy` against `base/` except `up.sh`'s base apply, which is
the one time base is meant to change. `down.sh` destroys `env/` and nothing else, and refuses to run
when `env/` has never been applied.

### Restoring the database: raise the plan numbers before the server answers (#2024)

From #2065 on, every real restore of the database has one more step, **before** the server answers again:
`service-pause-cli.js --after-restore`, first as a dry run with its count, then with `--apply <families>`. Without it, a
device can miss the next pause of its family's plan. The steps are in
[`docs/ops/runbook-service-pause.md`](../../docs/ops/runbook-service-pause.md). The restore drill does not need it,
because no server answers from its copy.

### Restoring the cache from a snapshot: delete the session-version keys first

`env/elasticache.tf` keeps one daily snapshot (ADR-0032). A snapshot is older than the database, and the
API only re-reads a session-version marker when the key is **absent**: a restored
`auth:session-version:<parentId>` therefore states a version older than `Parent.sessionVersion`, and
every revocation made after the snapshot reads as not made — for good, because the marker has no TTL.

So before the API serves traffic from a restored cache, delete those keys on the restored endpoint
(`REDIS_URL` of the stack — that endpoint also serves pub/sub and the refresh records, so the restore
is an operator step, not a script in this directory):

```bash
redis-cli -h <restored-endpoint> --scan --pattern 'auth:session-version:*' \
  | xargs -r redis-cli -h <restored-endpoint> del
```

They rebuild from Postgres on the next request, one row read per parent. Nothing else needs this: a
restored `revoked:token:*` or `revoked:device:*` can only revoke *more* than the database says, and a
missing one is restored by the load or by the device-row check. If a restore happens during an incident
and the keys cannot be deleted, the safe alternative is to treat every parent session as suspect and
rotate: nothing else in this stack makes a stale cache fail open.

The scripts keep the session start in `infra/terraform/.session-start` (gitignored), so the spend
line in `down.sh` covers the whole session rather than only the destroy. Set
`HOURLY_COST_USD=<value>` to override the built-in estimate.

### First apply (ordering matters)

`env/api_image` has no default, and the repository is created by **base**. On a fresh account:

```bash
# 1. Base only: repository, secrets, IAM, log group, certificate.
terraform -chdir=infra/terraform/base apply

# 2. Publish the ARM64 API image for this commit — see "Publishing the image" below.
gh workflow run api-publish.yml

#    Or, on a host with Docker and an AWS credential source, build and push it by hand:
#    docker buildx build --platform linux/arm64 -f services/api/Dockerfile #      --tag "${REPO}:${SHA}" --push .

# 3. Put "<repository URL>:<12-character sha>" (printed by the run) into env/api_image in
#    env/terraform.tfvars, then run:
./infra/terraform/up.sh
```

Tag by git sha rather than with a moving `:staging` tag: the task definition text is what makes ECS
replace a task, so a rebuild pushed to the same tag changes nothing that the apply can see. A new sha
is a new task-definition revision, which is what the re-run path (*Everyday use* above) registers.

On later sessions only `up.sh` is needed: base already has the repository, secrets and certificate.

## Turning store payments on (#620, #621, #685)

Nothing here is a secret and no key file is created at any point. If a page offers to create a service account
key, stop: this setup does not use one. Do staging first, then production with its own pool.
**In production** the API cannot reach Google. The exit service makes these calls with its own role (#637), so a
production plan with `play_billing` and without `closed_exit` fails. Do production's step 1 only once `closed_exit` is on.

**1. Google Cloud** (project owner; replace the CAPITALS). `ROLE_NAME` is the last part of the stack's
`play_billing_role_arn` output. In production it is always `osra-production-exit`, the exit service's role, which has
no AWS permission (*The closed exit* below). **Never trust `osra-production-api-task` there:** the API could then sign in
to Google by itself. In staging it is the API's SMS and WhatsApp role, or `<name prefix>-api-billing` without that one.

```bash
gcloud services enable iam.googleapis.com androidpublisher.googleapis.com iamcredentials.googleapis.com sts.googleapis.com pubsub.googleapis.com
gcloud iam service-accounts create play-billing --display-name="OSRA Play billing"
gcloud iam service-accounts create play-push --display-name="OSRA Play notices"
gcloud iam workload-identity-pools create osra-STAGE --location=global
gcloud iam workload-identity-pools providers create-aws aws-STAGE --location=global \
  --workload-identity-pool=osra-STAGE --account-id=AWS_ACCOUNT_ID \
  --attribute-mapping="google.subject=assertion.arn,attribute.aws_role=assertion.arn.extract('assumed-role/{role}/')" \
  --attribute-condition="assertion.arn.startsWith('arn:aws:sts::AWS_ACCOUNT_ID:assumed-role/ROLE_NAME/')"
gcloud iam service-accounts add-iam-policy-binding play-billing@PROJECT_ID.iam.gserviceaccount.com \
  --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/osra-STAGE/attribute.aws_role/ROLE_NAME"
```

Google wants 4 to 32 characters in the pool and provider names, so `aws` alone is refused.

`play-billing` gets no role on the project. Its only power comes from step 2.

**2. Play Console** (account owner). Users and permissions, invite `play-billing@PROJECT_ID.iam.gserviceaccount.com`,
for the Parent app only, with two rights: **View financial data** and **Manage orders and subscriptions**. Google adds
two read-only ones by itself, **View app information** and **View app quality information**, and locks the second on.
So four rights on one app is correct. Anything more is not: no account rights, no other app, no release rights. The
orders right includes refunds and cancelling, and Play does not tell staging orders from live ones.

**3. Play notices.** Create a Pub/Sub topic, let `google-play-developer-notifications@system.gserviceaccount.com`
publish to it, name the topic in Play Console under Monetisation setup, and add a push subscription to
`https://API_HOST/v1/billing/google/rtdn` that authenticates as `play-push` with that same address as audience.
Play Console takes **one topic per app**. While staging's topic is entered there, notices about real purchases go to
staging. **Before the first real sale**, enter the production topic instead and send Play's test notification to
prove it arrives; staging then gets no notices.

**4. App Store Connect** (account holder). Copy the Parent app's numeric Apple ID. Set the production and sandbox
server URLs to `https://API_HOST/v1/billing/apple/notifications`, version 2. Switch on Billing Grace Period.

Asking Apple again about a purchase (#815) also needs an **In-App Purchase key** (Users and Access, Integrations,
In-App Purchase; Account Holder or Admin). Apple names no way to limit it to the sandbox, to one app or to reading, so
treat it as opening live purchases:
- **Production:** only the closed exit holds it. `check-production-taskdef.mjs` refuses it on the API.
- **Staging:** its own key, only until the first real sale. **Revoke that key before then.**
- **To revoke:** the same page, Revoke Key. Account Holder or Admin. It cannot be undone; make a new key instead.
- The key file downloads once. Never send it through chat, the repo or a log.

**5. The stack.** Put `play_billing` and `apple_iap` in its tfvars (see `store_billing.tf`), never in the repo, and apply.
With one missing, that store's routes answer 503 and everything else works.

## Publishing the image

ECR stores images; it does not build them. `.github/workflows/api-publish.yml` builds the ARM64 image
on GitHub's arm64 runner and pushes it, using a role assumed with GitHub's OIDC token — no AWS access
key is stored in Actions, which is what ADR-0028 §8 requires of deploy access. It runs from
`workflow_dispatch` only, so a publish is a deliberate act:

```bash
gh workflow run api-publish.yml      # from main; the tag is the 12-character commit sha, always
```

It pushes `<repo>:<sha>` only — the repository is IMMUTABLE and there is no `:latest`, because a mutable
pointer in a task definition is how a "known good" deploy silently becomes a different image. A re-run
on the same commit fails at the push with "tag already exists", which is correct. `env/api_image` pins
the sha for the same reason: the task definition text is what makes ECS replace a task, so an image
rebuilt under a moving tag changes nothing the apply can see. The workflow
refuses to run in any repository other than `handfulofluck-lab/osra`, so a fork's copy cannot assume
the role.

### Two repository variables, set once after `base` is applied

Actions cannot read Terraform state, and the workflow is given no credential that could. Both values
come from repository variables:

```bash
gh variable set AWS_ECR_REPOSITORY   --body "$(terraform -chdir=infra/terraform/base output -raw ecr_repository_url)"
gh variable set AWS_PUBLISH_ROLE_ARN --body "$(terraform -chdir=infra/terraform/base output -raw publish_role_arn)"
```

`base` creates neither the OIDC provider nor the role until `github_repo` names the repository — for
this one, `github_repo = "handfulofluck-lab/osra"` in `base/terraform.tfvars` — and both outputs are
empty until then. The workflow's first step fails with the command to run when either variable is
unset.

**A third, for the model evaluation (ADR-0033).** `ai-eval-bedrock.yml` assumes its own role, which can
call Bedrock models in EU regions and nothing else, to score the synthetic evaluation set:

```bash
gh variable set AWS_BEDROCK_EVAL_ROLE_ARN --body "$(terraform -chdir=infra/terraform/base output -raw bedrock_eval_role_arn)"
```

It trusts the same subject as the publish role (this repository's `main`). It cannot subscribe to an AWS
Marketplace model, so a Claude candidate answers `AccessDeniedException` until Karim has accepted its
terms in the account (ADR-0033, his decision 1); Amazon's Nova models need no subscription.

### What the role can and cannot do

`osra-staging-publish` trusts exactly one subject — the `main` branch of `handfulofluck-lab/osra`, in the
`repo:OWNER@OWNER-ID/REPO@REPO-ID:ref:refs/heads/main` form GitHub uses for repositories created after
2026-07-15 — with audience `sts.amazonaws.com`; any other repository, branch, tag, environment or pull
request is refused by STS. Its inline policy grants
`ecr:GetAuthorizationToken` (account-wide, because ECR cannot scope the login token to a repository)
and `BatchCheckLayerAvailability`, `InitiateLayerUpload`, `UploadLayerPart`, `CompleteLayerUpload`,
`PutImage`, `BatchGetImage` and `DescribeImages` on the `osra-staging/api` repository only. It cannot
read secrets, run tasks, deploy, or touch another repository or service. It can add a new tag to that one
repository but cannot replace one: tags are `IMMUTABLE` (`base/ecr.tf`), so a published sha always names
the image it was first pushed as.

### Local fallback

A host with Docker and an AWS credential source can still publish by hand. It produces the same image,
because the workflow builds the same Dockerfile for the same platform:

```bash
REPO="$(terraform -chdir=infra/terraform/base output -raw ecr_repository_url)"
SHA="$(git rev-parse --short=12 HEAD)"
aws ecr get-login-password --region eu-north-1 \
  | docker login --username AWS --password-stdin "${REPO%%/*}"
docker buildx build --platform linux/arm64 -f services/api/Dockerfile --tag "${REPO}:${SHA}" --push .
```

### Staging QA analyzer image

Enable `staging_qa_analyzer_publisher_enabled` in the reviewed Stockholm staging **base**
configuration. Pin the staging account in `allowed_account_ids` and retain the existing
immutable GitHub OIDC subject. This creates the separate immutable `osra-staging/qa-ai-engine`
repository and a publisher that can push and verify images in that repository only.

After base is applied and the repository settings are approved, pass the references directly
to GitHub so the account-bearing values stay masked in job logs. These references confer no
access by themselves. GitHub Actions obtains short-lived credentials through OIDC.

```bash
terraform -chdir=infra/terraform/base output -raw staging_qa_analyzer_repository_url \
  | gh secret set AWS_STAGING_QA_ANALYZER_REPOSITORY --repo handfulofluck-lab/osra
terraform -chdir=infra/terraform/base output -raw staging_qa_analyzer_publish_role_arn \
  | gh secret set AWS_STAGING_QA_ANALYZER_PUBLISH_ROLE_ARN --repo handfulofluck-lab/osra
```

Once the reviewed staging QA adapter and publisher workflow are on `main`, dispatch
the publisher with `gh workflow run staging-qa-analyzer-publish.yml --ref main`. The run tags
the `linux/amd64` image with the full commit SHA and verifies the registry digest, architecture
and revision. A rerun verifies and reports the existing image for the same commit.

Use the digest from the successful run summary for `staging_qa_analyzer.image_digest` in
the separately reviewed staging **env** plan. Publishing does not start the analyzer,
arm capture, or change the API. Provision the approved prompt, fixture approval and QA
pairing through the separate private runtime configuration.

### Live WhatsApp verification on staging (#1689)

Link the staging sender in AWS End User Messaging Social in Frankfurt and confirm that its
authentication template is approved. In private staging tfvars, set `staging_whatsapp.phone_number_id`
to the linked AWS phone number ID. Use the approved template name and fallback language, which
default to `osra_verification_code` and `en`. Leave `template_languages` empty for the first
rollout. When the API supports per-parent language selection (#1691), add only the languages
whose templates Meta has approved for that sender.

Review the task definition diff against the last healthy revision before the rollout. The API sets
`OTP_CHANNEL=whatsapp`, `WHATSAPP_PROVIDER=aws`, `AWS_WHATSAPP_REGION=eu-central-1`,
`WHATSAPP_ORIGINATION_PHONE_NUMBER_ID`, `WHATSAPP_TEMPLATE_NAME`, `WHATSAPP_TEMPLATE_LANG` and
`WHATSAPP_META_API_VERSION=v25.0`. The API also receives `WHATSAPP_TEMPLATE_LANGS` when
approved languages are configured.
The runtime role gets `social-messaging:SendWhatsAppMessage` for the linked phone number only.
Compare the planned policy resource with the ARN returned by AWS for the linked number. The
API environment uses the `phone-number-id-` ID and the policy ARN path uses its suffix.
Preserve the existing SMS/SOS, QA and secret settings. Use the last healthy task revision for
rollback if the verification flow fails.

Use the authorized staging recipient to confirm delivery in WhatsApp, a successful code entry, a
refused wrong code and the resend timer. If the existing staging email mirror covers the recipient,
AWS accepts the WhatsApp send first and the API then attempts the email copy. A mirror receipt
alone does not establish that the message arrived in WhatsApp.

## Seed data is part of `up`, and mandatory

The database does not survive `down`, and the API exits at boot when its Prisma client and the
database schema disagree (`services/api/src/lib/schemaSync.ts:65-86`). So `up.sh` seeds after the
first env pass (which deliberately creates no ECS service — see *Everyday use* above):

```bash
aws ecs run-task --cluster "$cluster" --task-definition "$taskdef" --launch-type FARGATE \
  --network-configuration "awsvpcConfiguration={subnets=[$subnets],securityGroups=[$sg],assignPublicIp=DISABLED}" \
  --overrides '{"containerOverrides":[{"name":"api","command":["sh","scripts/migrate-and-seed.sh"]}]}'
```

then waits for it to stop and fails `up.sh` if the container exits non-zero.

**Why a one-off ECS task and not a local command:** RDS has no public endpoint (`publicly_accessible
= false`, no `0.0.0.0/0` rule) and the private subnets reach the internet only through the NAT, so a
workstation cannot connect at all. Running the same task definition inside the VPC needs no local
Postgres, no VPN and no copy of the database password — `DATABASE_URL` arrives from Secrets Manager
exactly as it does for the API. The equivalent manual commands are
`pnpm --filter @familyshield/api db:migrate` and `pnpm --filter @familyshield/api db:seed`
(`services/api/package.json:10-13`, seed at `services/api/scripts/seed.ts`) — valid only from a host
that can already reach the private endpoint.

The seed is idempotent (`services/api/scripts/seed.ts` upserts the demo family), so a second `up.sh`
in the same session is harmless and re-runs it against the existing database.

**The demo parent's password is not in this repository.** The seed refuses to run when
`NODE_ENV=production` and `SEED_DEMO_PASSWORD` is unset (`services/api/scripts/seed-password.ts`,
covered by `services/api/test/seed-demo-password.test.ts`). The task definition injects it from
`osra-staging/demo-password`, a `random_password` in base, so the demo login is the same for the life
of base rather than per session. Read it when a manual login against staging is needed:

```bash
aws secretsmanager get-secret-value --secret-id osra-staging/demo-password \
  --query SecretString --output text
```

Only outside production does the seed fall back to the old default, for a local `db:seed` against
docker-compose (which is why the test guides still print it).

The seed task uses the API image, so that image must carry `prisma`, `tsx` and `scripts/seed.ts`.
`services/api/Dockerfile` installs devDependencies (`--prod=false`) and copies the service, but both
its install and build end in `|| true` — a broken install still produces an image that only fails at
`CMD` (`docs/RELEASING.md` says the same). Check once per release:

```bash
docker run --rm --network none --workdir /app/services/api <image> \n  node_modules/.bin/prisma --version && node_modules/.bin/tsx --version
```

## HTTPS: release mode vs non-release mode

`base/terraform.tfvars` controls it:

| Setting | Result |
|---|---|
| `domain_name = ""`, `certificate_arn = ""` | **Non-release mode.** No certificate exists, so `env` creates **no HTTPS listener** — there is no 443 target at all. The port-80 listener forwards to the API over plain HTTP, and `api_url` is `http://<alb-dns>.` |
| `domain_name` set, `hosted_zone_name` set | release mode: base creates an ACM certificate, publishes its DNS validation records in Route 53, waits for validation, and outputs the ARN **and the zone id** |
| `certificate_arn` set, `hosted_zone_name` set | release mode with a certificate you issued elsewhere; the zone id is still read, so the API record is created |
| `certificate_arn` set, `hosted_zone_name = ""` | HTTPS works on the ALB's own DNS name, but no record is created and `api_url` stays on that name |

Whenever a certificate exists, the port-80 listener is a **301 redirect to HTTPS** and the 443
listener forwards to the target group.

In release mode `env/dns.tf` creates an **A record alias** from `domain_name` to this session's ALB.
That is what makes the printed `api_url` resolve: every `up` produces a new ALB DNS name, so without
the alias the hostname pointed at nothing. The record lives in `env` because the ALB it targets is
per-session; the name and the zone id come from `base`'s outputs, so the two stacks cannot disagree
about the hostname the certificate was issued for (`env` has no `domain_name` variable of its own).

**Non-release mode requires a narrowed `allowed_cidrs`.** `env` refuses to plan a port-80 forward to
the whole internet: `aws_lb_listener.http` carries a `precondition` that fails unless a certificate
exists or `0.0.0.0/0` is absent from `allowed_cidrs` — otherwise the API would be served in cleartext
to anyone. The default `allowed_cidrs = ["0.0.0.0/0"]` is therefore only usable in release mode; for
a non-release run put your own address there (for example `203.0.113.7/32`).

## What each stack creates

`base`:

- ECR repository `osra-staging/api` with scan-on-push and a 14-day untagged-image lifecycle.
- Five Secrets Manager entries (`osra-staging/database-url`, `-jwt-secret`, `-vault-key`,
  `-demo-password`, `-fcm-service-account`), with `JWT_SECRET`, `VAULT_KEY` and the demo password
  generated here and kept across sessions. The FCM entry's container is Terraform's and its value is
  not: it is a Google-issued credential, written out of band and never in state.
- Optional ACM certificate + Route 53 validation records (release mode).
- IAM task execution role: ECR pull, logs, and read those five secrets.
- When `github_repo` is set: a GitHub OIDC provider and the `osra-staging-publish` role, limited to
  pushing images to that one repository (`Publishing the image` above).
- CloudWatch log group `/ecs/osra-staging-api`, 14-day retention.

`env`:

- VPC `10.20.0.0/16`; two public subnets (ALB, NAT) and two private subnets (tasks, PostgreSQL,
  cache) across two AZs; internet gateway; **one** NAT gateway and EIP; route tables.
- Four security groups: ALB (80, and 443 only with a certificate), API (3000 from the ALB only),
  PostgreSQL (5432 from the API only), cache (6379 from the API only). The database has no
  `0.0.0.0/0` rule anywhere.
- RDS PostgreSQL 16, `db.t4g.micro`, 20 GB gp3, **single-AZ** by default, **no automated backups**,
  encrypted, not publicly accessible, no final snapshot.
- ElastiCache, one `cache.t4g.micro` node, no snapshots.
- ECS cluster, ARM64 Fargate task (512 CPU / 1024 MiB), service with 2 tasks (created after the
  seed, and waited on to steady state), autoscaling 2–4 on average CPU and ALB requests per target,
  circuit breaker with rollback.
- ALB, target group on `/health`, HTTP listener (plus HTTPS when base has a certificate, with the
  HTTP→HTTPS 301).
- A Route 53 alias from `base`'s `domain_name` to the ALB, when `base` knows both the name and the
  zone. Without it the hostname has no record and `api_url` prints the ALB's own DNS name instead.
- The `DATABASE_URL` secret version for this session.

## Cache engine — Redis 7.1, not Valkey

`env/elasticache.tf` uses engine `redis`, version `7.1`, parameter family `redis7`.

On 2026-10-22, in `me-central-1`, `aws elasticache describe-cache-engine-versions --engine valkey`
returned `InternalFailure` on three consecutive attempts, while `--engine redis` listed 6.2, 7.0 and
7.1. The API's ioredis client speaks the same protocol. That observation is historical — staging ran
in that region then and runs in `eu-north-1` now (ADR-0030). The lookup was repeated in Stockholm
afterwards and lists valkey **7.2, 8.0, 8.1, 8.2, 9.0 and 9.1**, so `redis` 7.1 is valid there; the
remaining reason to keep it is that staging should match production's family until production is proven.
Switching staging to valkey is its own small change (`engine = "valkey"`, `engine_version = "8.2"`,
family `valkey8`), and it costs nothing to try because `env` is destroyed and rebuilt every session.
**Production must recheck Valkey in Frankfurt (`eu-central-1`) before it matters** (ADR-0028 names
Valkey, ADR-0030 decision 6 asks for one staging run in Frankfurt before go-live).

## Production — Frankfurt (`eu-central-1`), account `osra-production` (#714)

Production is the **same two stacks** with `production.tfvars`, in the member account `osra-production`, reached by
assuming a role from the management-account deployer (no key inside the production account). It is long-lived:
`down.sh` refuses it, and RDS and the ALB carry deletion protection.

### What production changes

| Setting | Staging | Production |
|---|---|---|
| API tasks | 0.5 vCPU / 1 GiB, 2-4 | 1 vCPU / 2 GiB, 2-6 |
| NAT gateways | 1 | 2 (one per AZ) |
| PostgreSQL 16 | `db.t4g.micro`, single-AZ, 20 GB, no backups, deletable | `db.t4g.small`, **Multi-AZ**, 50 GB growing to 200, **14 days point-in-time restore**, deletion protection, final snapshot, Performance Insights (7 days, free), changes wait for the window (03:00 UAE backups, Friday 04:00 UAE maintenance) |
| Cache | 1 node, plaintext | primary + replica, automatic failover, **TLS** (`rediss://`, which ioredis handles on its own — `services/api/test/redis-url-tls.test.ts`) |
| HTTPS | `api.staging.osratech.com` | `api.osratech.com`, TLS 1.2/1.3 policy, HTTP → HTTPS 301 |
| WAF | none | AWS managed IP-reputation, known-bad-inputs and common rules; per-IP rate rule (2,000 / 5 min) in **count** mode for the first two weeks |
| Alarms | Redis memory and low CPU credits, no action | SNS topic `osra-production-alarms` (e-mail to **two different addresses**, `alarm_email` and `alarm_email_secondary`) for ALB 5xx, unhealthy targets, ECS CPU/memory, RDS CPU/storage/connections, Redis memory and low CPU credits per node |
| Budget | hand-made `osra-monthly` | `osra-production-monthly`, US$400: forecast 100%, actual 80% and 100%, to both alarm addresses |
| Logs / secrets | 14 days / 0-day recovery | **exactly 90 days** (the privacy policy promises at most 90) / 7-day recovery |
| Database TLS | `rds.force_ssl = 1` in `osra-staging-postgres16` | the same, pinned in `osra-production-postgres16` |
| Task egress | 443 to anywhere; 5432/6379 to RDS/Redis only | the same |
| Image repository | immutable tags, scan on push | the same, enforced by the guard, never force-deleted |
| Seed | demo family | **migrations only** (`prisma migrate deploy`); no demo data and no demo-password secret |
| GitHub OIDC | publish + Bedrock evaluation roles | publish role only |
| Audit | none | organisation CloudTrail (all accounts and regions, log file validation, bucket and KMS key in the **management** account, `org-audit/`); GuardDuty with RDS login and S3 data monitoring, severity 7+ mailed; VPC flow logs (S3), WAF logs (query string, authorization, cookie and `x-familyshield-signature` redacted; allowed pairing requests left out, because the code is in the address) and the PostgreSQL log (CloudWatch), each kept exactly 90 days; no ALB access logs (they would store the WebSocket ticket from the query string); trail bucket under S3 Object Lock (GOVERNANCE by default, `trail_lock_mode = "COMPLIANCE"` makes it unremovable); GuardDuty also in the management account (home region and us-east-1) |
| Alarm topic key | — | a customer KMS key that CloudWatch and EventBridge may use (the AWS-managed `aws/sns` key silently blocks alarm delivery) |
| Secret values in state | JWT, vault key, DB password generated by Terraform | **none** (`secrets_out_of_band`): RDS-managed master password, `production-secrets.sh` for the rest; state bucket encrypted with a customer KMS key, readable only by the deploy role |
| Database / cache access | master user, plain Redis | API as `osra_api` (rows only), TLS verified against the RDS CA (`sslaccept=strict`), Redis AUTH token |
| `INTERNAL_HMAC_SECRET` | not set | generated fresh in Secrets Manager, passed as a `secrets` entry; `internal_hmac_secret_fingerprint` output (SHA-256 prefix) is the #637 evidence that it differs from any exposed value |

### Order of steps (plan first; every apply needs Karim's written go and Ahmed's #637 sign-off)

Run from a **separate worktree** that has only `production.tfvars` files: `up.sh` refuses production while a staging
`terraform.tfvars` sits next to it, because Terraform would load it automatically.

0. **Organisation trail (once, from the management account).** `aws organizations enable-aws-service-access
   --service-principal cloudtrail.amazonaws.com`, then `org-audit/` with `backend/org-audit.hcl` and
   `org-audit/org-audit.tfvars` (copied from the examples): plan to a file, read it, apply it. This was done in
   November 2026. From then on, see "The organisation stack is applied in named steps" below.
1. **State bucket.** `cp bootstrap-state/production.tfvars.example bootstrap-state/production.tfvars`, fill it, then
   `terraform -chdir=bootstrap-state init` and `plan -var-file=production.tfvars`. Apply creates the versioned,
   encrypted, TLS-only bucket `osra-terraform-state-<prod-account-id>-eu-central-1`.
2. **Backend and variable files.** Copy `backend/production-{base,env}.hcl.example` and
   `{base,env}/production.tfvars.example` to their gitignored names and fill the `<...>` values.
3. **The API zone, then the delegation.** First apply only the zone:
   `terraform -chdir=base apply -var-file=production.tfvars -target=aws_route53_zone.api`, read
   `terraform -chdir=base output hosted_zone_name_servers`, and add one `NS` record `api.osratech.com` with those four
   values to the `osratech.com` zone in the management account. Until that record exists the certificate cannot
   validate and a full base apply would wait on it.
Every production step is **plan to a file, read it, apply exactly that file** (`up.sh` never applies a plan nobody
saw), and `AWS_PROFILE` must be named explicitly (it never falls back to the staging profile). With
`environment = "production"` both stacks refuse to plan unless every protection in the table above is set
(`*/production_guard.tf`), so a line missing from a hand-copied tfvars fails loudly instead of creating production
without backups.

4. **Plan base:** `OSRA_ENV=production AWS_PROFILE=<profile> ./infra/terraform/up.sh` saves `base/production.tfplan`
   and stops when base has changes (env is only planned against an applied base).
5. **Apply base:** the same command with `OSRA_PROD_APPLY=yes` applies that saved file and nothing else.
6. **Publish the image** to the production repository over OIDC:
   `gh workflow run api-publish.yml --ref main -f target=production`. Once, after base is applied, set the two
   production variables from production base's outputs:
   `gh variable set AWS_PRODUCTION_ECR_REPOSITORY --body "$(terraform -chdir=infra/terraform/base output -raw ecr_repository_url)"`
   and the same for `AWS_PRODUCTION_PUBLISH_ROLE_ARN` (`publish_role_arn`). The workflow refuses a role and repository
   from different accounts, or a repository not named `osra-production/api`. Name the published sha (12 characters)
   in `env/production.tfvars` as `api_image`.
6b. **Secret values, once:** `AWS_PROFILE=<profile> ./infra/terraform/production-secrets.sh`. It writes JWT_SECRET,
   INTERNAL_HMAC_SECRET (printing only its 12-character fingerprint, for #637), VAULT_KEY, the osra_api password,
   the Redis AUTH token (set on the cache with ROTATE, then SET; passed as `file://`, never on a command line),
   REDIS_URL and DATABASE_URL straight into Secrets Manager as the production role. No value is printed and none
   enters Terraform state; a second run changes nothing. Never put a value in a tfvars file.
   **On the production stack applied 14 Nov 2026, the first run must be `production-secrets.sh --rotate-all`.**
   That stack was applied before `secrets_out_of_band`: Terraform wrote the JWT secret, vault key, HMAC secret and
   database URL, so those values sit in the state file and its older versions. Turning the switch on removes the
   resources but not the values; `--rotate-all` replaces every one, which is free now (empty database, no token
   issued). Then post `aws secretsmanager describe-secret` (version ids and dates only) for each, showing the
   current versions were created by that run. The older state objects in the bucket still hold the retired values
   until their 90-day expiry: they are worthless after the rotation, and **no one restores state from them**.
   Rotating later (`--rotate-all`) signs every user out and orphans data sealed with the old vault key, so on a
   stack with users it is a planned operation.
7. **Schema phase:** plan again (env, `OSRA_PROD_PHASE=schema`, the default): the first time it creates everything but
   the service (the very first time, with no state yet, with `OSRA_PROD_FIRST=yes`); on an upgrade it registers only the
   two new task definitions, the API's and db-admin's. A state that can't be read stops it. Apply it with `OSRA_PROD_APPLY=yes`: after
   the apply, `up.sh` assumes the production role for its CLI calls, checks the account, makes a backup
   and runs the **db-admin** task (`env/db_admin.tf`): `prisma migrate deploy` as the master user (password from the
   RDS-managed secret), then it creates `osra_api`, sets its password as a SCRAM-SHA-256 verifier computed in the
   task (the password itself never appears in SQL or a database log) and grants it rows only — no DDL, no
   ownership. The task has its own execution role; the API's role cannot read the master or the osra_api password. The API itself
   connects as `osra_api` with `DATABASE_TLS_VERIFY=required` and Prisma's verifying TLS form.
   Before the backup, `up.sh` refuses when the two tasks have different images. A migration gives up after 5 seconds on
   a table that somebody holds: look at `_prisma_migrations` first, mark the entry with `prisma migrate resolve
   --rolled-back <name>`, and only then run it again.
8. **Service phase:** `OSRA_PROD_PHASE=service`, plan, read, apply: creates the service or rolls it onto the new task
   definition.
   Plan and apply first compare the **dates** of the stored values with `lib/secret-dates.sh` and refuse when a value is
   older than the rule it must follow. No value is read. A change that alters the form of a stored value updates the
   date there in the same pull request, and the value is written again before the next start.
   **Before the first start, and after any stored value was written again,** prove it with two one-off tasks of the
   service's own task definition (private subnets, API security group, not behind the load balancer):
   - `node scripts/check-db-tls.mjs`: every row as expected, exit code 0;
   - the server itself (`node dist/server.js`), asked from inside the same task for `/health`, `/health/deep` and
     `/health/ready`: all 200, then the task is ended.

   On 26 December 2026 the first start was refused because `database-url` was three days older than its rule: the task
   exited at `assertDatabaseTls`, and the circuit breaker stopped after three tries. A failed first creation leaves the
   service marked `tainted` in the state, so the next plan shows it **replaced** (1 destroy, 1 add).

### E-mail (production, `base/email.tf`)

The API sends as `osratech.com` through SES in eu-central-1. Once, in this order:

1. Set `email_domain = "osratech.com"` in `base/production.tfvars`, then plan and apply base (steps 4 and 5).
2. `terraform -chdir=base output email_dkim_records` prints three CNAMEs. Add them to the `osratech.com` zone in the
   management account. Only add: the zone already holds staging's three DKIM records, `_dmarc` and
   `bounce.osratech.com`, and none of those change. The bounce name here is `bounce.api.osratech.com`, in our own zone.
3. Wait until SES has verified the domain (usually minutes):
   `aws sesv2 get-email-identity --email-identity osratech.com --query '[VerifiedForSendingStatus,DkimAttributes.Status,MailFromAttributes.MailFromDomainStatus]'`
4. Set `email_provider = "ses"` and `email_from` in `env/production.tfvars`. The guard refuses this before step 1.
5. **Leave the sandbox.** A new account may only mail verified addresses, 200 a day. Lifting that is a request to AWS
   (`aws sesv2 put-account-details`, transactional mail, `https://osratech.com`), not Terraform. Until AWS agrees,
   use tester addresses at `osratech.com`. One verified on its own is probably refused by the role (proof 3 below).

The task role `osra-production-api-task` may call `ses:SendEmail` as that domain and nothing else. Two alarms ring
before AWS would review the account: bounces above 3% and complaints above 0.05%. Two more ring when unusually many
e-mails leave: over 50 in an hour or over 150 in a day. Nothing is held back, because a cap could silence an SOS. Raise
the numbers in `env/email_alarms.tf` before many families join. Three ring on the first SOS e-mail that was refused, or
that never left.

**Proof before the first real family** (Ahmed's review of #1982). Post each result on #637 without any address:

1. One message the API sent, delivered to a tester, whose `Authentication-Results` header shows `dkim=pass` and
   `dmarc=pass` for `osratech.com`.
2. One send from another domain, made with the task role, refused with `AccessDenied`.
3. While the account is in the sandbox: one send to a tester, made with the task role. Expect a refusal for an address
   verified on its own, because in the sandbox SES also asks for permission on the recipient's identity (staging
   needed a second policy for this). Use tester addresses at `osratech.com`: the role already covers that identity.
   **Never widen the role to `identity/*`.** Another address needs a security review first.

**The way back.** `aws sesv2 put-account-sending-attributes --region eu-central-1 --no-sending-enabled` stops every e-mail
of the live server at once, `--sending-enabled` starts it again. While it is off, sign-up, reset and SOS e-mails fail, so
use it only when the e-mails themselves do harm, and only with Karim's yes. Leave the domain, its DNS records and
`email_provider` as they are: the guard refuses production without e-mail. Removing them for good is a plan of its own.

**A parent gets no e-mail.** An address that bounced or complained goes on the account's suppression list. SES then
accepts a send and drops it, so the API sees no error. Only Claude or Codex may do this, with the production
role, and only after the parent wrote to support from another address or confirmed by another channel:

1. Look: `aws sesv2 get-suppressed-destination --region eu-central-1 --email-address <address>`. `NotFoundException`
   means it is not suppressed, so look elsewhere. Otherwise note the `Reason` and the date.
2. `BOUNCE`: ask the parent to check that the address is right and the mailbox takes mail. `COMPLAINT`: the parent
   marked OSRA as spam, so remove it only if they ask for our mail again.
3. Remove: `aws sesv2 delete-suppressed-destination --region eu-central-1 --email-address <address>`, then ask the
   parent to request the message again. If it bounces again, do not repeat this: change the account's address.
4. Record the date, reason and who did it in the support case. Never put the address on GitHub.

### Who may create an account (`signup_allowed`)

Until families may join, production accepts sign-ups only from the addresses whose digests are in `signup_allowed`
(`env/production.tfvars`); the guard refuses to plan without it. Keep the addresses themselves in the team's private
list of test accounts, never on GitHub. A digest of a guessable address can be guessed, so treat the value as private too.

- Digest of one address, in lower case: `printf '%s' "$ADDRESS" | sha256sum | cut -d' ' -f1`.
- Adding or removing one is an ordinary service-phase plan and apply. Removing one stops a new account only. An
  account that exists keeps working until it is deleted.
- An invited second parent registers too, so that address must be listed as well.
- Proof after each apply: a listed address can register; another one gets `403 signup_closed`.
- `"open"` lets everyone sign up. It needs Ahmed's `Security-signoff:` on #637 and Karim's separate go.

`allowed_cidrs` is the second lock, in front of the whole API. The list still holds when that one has to be wide,
for example for store reviewers.

### Names production may look up (`env/dns_allow_list.tf`)

Production's network resolves only the names listed there. Every other lookup fails, is logged and rings
`osra-production-dns-blocked`. A new provider therefore needs its name added first, by a reviewed change. After an
apply, prove it from a one-off task in the API's subnets and security group: each listed name resolves, and
`bedrock-runtime.eu-central-1.amazonaws.com` and `example.com` do not.

### The closed exit (`env/closed_exit.tf`)

With `closed_exit = true` the subnets of the API and the database task have no route to the internet, and both NAT
gateways go. AWS is reached through private endpoints that accept only our own account's identities. Push messages and
questions about Google Play purchases go through a small service of our own, `osra-production-exit`: two tasks from the API image, running
`dist/egress/sender.js`. The API asks it to send one push. It accepts only messages that OSRA builds
(`services/api/src/lib/push/messages.ts`), and sends them to our own Firebase project and Apple apps. It holds the two
push keys, and the API then holds none.

With `play_billing` set it also answers three questions, and nothing else about payments:

| Request | What the exit does |
|---|---|
| `POST /play/verify` with a purchase token | Reads that purchase of our own app from Google |
| `POST /play/acknowledge` with a token and a product | Tells Google that the plan was delivered |
| `POST /google/keys` | Fetches Google's public keys, with which the API checks a Play notice |

The exit signs in to Google with its own AWS role and keeps the access token to itself. The API gets the purchase, or a
short reason. App Store payments need no outside call.

A log line holds the time, `google`, `apple` or `unknown`, the decision and a fixed reason. Nothing the caller sent is
logged. A request that is not valid HTTP counts as refused too. The resolver's own query log
(`env/dns_allow_list.tf`) does hold looked-up names. It is a separate log and needs its own review.

**What catches an attempt to get out:**

| Attempt by an API task | What stops it | Log | Alarm |
|---|---|---|---|
| Direct connection to a listed name, such as `fcm.googleapis.com` | The name resolves, then the security group refuses | `/vpc/osra-production-blocked` | `osra-production-direct-attempt` |
| Direct connection to a raw address, any port | The security group refuses | `/vpc/osra-production-blocked` | `osra-production-direct-attempt` |
| A name that is not listed | The DNS filter answers that it does not exist | `/aws/vendedlogs/route53/osra-production` | `osra-production-dns-blocked` |
| Anything but one of OSRA's messages or the questions above, sent to the exit | The sender answers 400, 404 or 405 | `/ecs/osra-production-exit` | `osra-production-exit-refused` |
| Another account's S3 bucket | The endpoint policy refuses | None: a gateway endpoint keeps no log | None |
| Very many valid pushes | Nothing. They are sent | `/ecs/osra-production-exit` | `osra-production-exit-volume-burst` over 100 in 5 minutes, `-hour` over 400 in an hour |

**What remains open, for acceptance on #637:**

- A taken-over API can still choose the device token and, for some messages, a delivery id in the shape of a UUID.
  That is a narrow way out: to our own Firebase project, to Apple, or to a phone the attacker controls whose token
  is valid for our apps. A few hundred pushes an hour stay under the alarm. The token field holds up to 4,096
  characters, so small pieces of data could leave in it.
- With Play payments on, it can also pass a made-up purchase token of up to 4,096 characters to Google, and learn about
  a purchase of our app whose token it already has. Google is the only one who sees the token.
- **E-mail is a wide way out.** The API may mail any address through the private SES endpoint. The role limits the
  sender, not the receiver or the text, so a taken-over API could send any content to anybody. We are told when it is
  unusually many (`env/email_alarms.tf`), not when it is one large message. Later, e-mail could go through the exit like
  the pushes, which would send only OSRA's own templates.
- **The API's own answers.** The API talks to the internet through the load balancer. A taken-over API can hand out
  data in an answer to whoever asks it. No closed exit stops that. "Closed" does not mean that nothing can leave.
- **Texts and WhatsApp have no way out.** There is no private endpoint for them and their names are not on the DNS
  list. Sign-in codes and SOS by text need that step first, with its own security review.
- The exit itself can reach any address on port 443. The API and the exit run the same image, so a bad image is not
  contained there: it would run in the exit as well, next to the push keys. What limits this is how images are built,
  reviewed and pinned, not the network. The exit has no database access, no other secret and no child data except
  the tokens that pass through.
- An attempt on another account's S3 bucket is refused but not seen.

**The one exception to "our own account only".** ECR hands out image layers from a bucket that AWS owns. The S3
endpoint therefore allows `s3:GetObject` on `prod-eu-central-1-starport-layer-bucket`, next to our own release bucket,
and nothing else: no write and no list. Without it no task starts. With `restore_record_enabled` it also allows list, read
and write on the restore record's bucket, which is our own.

**Adding a call to another provider** means adding a named operation to the sender, with its own
fixed address and fields. There is no general tunnel.

It needs `ai_engine` (its endpoints and private zone) and `push_enabled`. Switching it on or off interrupts pushes for a
few minutes, so do it while the API runs no tasks. Without it, the guard refuses to run the API after 2 January 2027.

**Proof on the live network, before the first real family.** Use a one-off task with the API's task definition, subnets
and security group, and a `node` command. Post the results on #637:

1. Direct connections to `1.1.1.1:443`, to `1.1.1.1:53` and to `fcm.googleapis.com:443` time out, over IPv4 and IPv6,
   and a lookup of `example.com` fails. The table's two logs show them, and the two alarms ring.
2. The API's running task definition holds no push key (`node scripts/check-production-taskdef.mjs`).
3. The sender answers 400 to a push with a title of the caller's own and to one with an extra data field, and 404 to
   any other path. `CONNECT example.com:443` gets 405, and bytes that are not HTTP get 400.
4. The alarm `osra-production-exit-refused` rang for step 3.
5. A real alert reaches an Android and an iPhone parent, a wake and a ring reach a child iPhone, the API starts from its
   secrets, and one e-mail goes out.
6. Cold start in each zone: with the service limited to one private subnet, then to the other, a fresh task pulls its
   image, reads its secrets and becomes healthy.
7. Stop one of the two sender tasks while pushes run. Google and Apple pushes both go on through the other. Check each
   on its own. The task that replaces the stopped one opens its own HTTP/2 connection to Apple.
8. Google's sign-in token is fetched, used, and fetched again after it expires (one hour), with a delivery after it.
9. Stop both. The app still signs in, reads and saves. Pushes fail and are not sent any other way, and the alarm
   `osra-production-exit-down` rings within about 5 minutes. Then start both again and send one push.
10. With Play payments on, after steps 1 and 2 of *Turning store payments on*: a test purchase switches the plan on and
    Play Console shows it as confirmed. A Play notice is accepted. A one-off task with the API's role is refused by Google
    when it asks for a sign-in, and `/play/verify` with words in place of a token gets 400.
11. `aws ec2 describe-route-tables` shows no `0.0.0.0/0` route for the private subnets, and
    `aws ec2 describe-security-group-rules` shows no address range in the API group's outbound rules.

### The restore record (production, `base/restore_record.tf` and `env/restore_record.tf`)

A restored database holds again what families had deleted or withdrawn since the backup. With `restore_record_enabled`
in base and then in env, the API copies each such act into numbered files in its own bucket, and does not start on a
database that is older than these files (`services/api/src/lib/restoreRecord.ts`). Only the API's role may read and
write files, and nobody may overwrite or delete, administrators included. Files go after 21 days. It works with and
without the closed exit. If the roles have an upper limit (`permissions_boundary_arn`), it must allow this bucket first.

**After a restore.** Each step has its own check, and its result is written down before the next one:

1. Automatic scaling off (both limits 0), then the API at 0 running tasks. Nothing may still talk to the old database.
2. Choose the new word for `restore_id`, 1 to 64 letters, digits, dots, colons, dashes or underscores. Set it in env and
   read it back from the task definition **before** `DATABASE_URL` points anywhere else.
3. Restore the database under a **new** address and never give it the old name: the address is one of the signs by which
   the API knows a restored database. Write down how long the restore took. It must be more than 10 minutes.
   Give the restore the old database's subnet group, security group, parameter group, two zones and
   `--deletion-protection`, and call it `osra-production-postgres-<end>`. Then
   `aws rds modify-db-instance --manage-master-user-password --apply-immediately`: a restore does not take that over.
4. Hand the new database to Terraform. The old one stays as it is, and Terraform no longer knows it:
   1. Keep a copy of the state: `terraform -chdir=infra/terraform/env state pull > <private file>`.
   2. Set `db_restored_as = "<end>"` in `env/production.tfvars`, then `state rm aws_db_instance.main` and
      `import -var-file=production.tfvars -var environment=production aws_db_instance.main osra-production-postgres-<end>`.
   3. Plan with `-target` for `aws_db_instance.main`, `aws_ecs_task_definition.api`, `aws_ecs_task_definition.db_admin`,
      `aws_iam_role_policy.db_admin_secrets` and `aws_route53_resolver_firewall_domain_list.allowed`. Without the last
      one no task can look up the new address. No full plan yet: it would start the API. `up.sh` refuses to apply a plan
      that renames, replaces or deletes the database.
   4. Write `schema` to `env/production.tfplan.phase` and apply with `up.sh`. It takes a backup of the new database and
      runs the migrations there.
   5. `production-secrets.sh --database-url` writes the new address and reads it back. It must name the new database.
      **Never `--rotate-all` here.**
   6. Take a fresh copy of this database.
5. Run `node dist/scripts/restore-replay.js check --lost-at <time>` as a one-off task from the **API's** task definition,
   in its subnets and security group. The db-admin task has neither Redis nor the role.
6. A person compares the numbers of each kind and says go.
7. Right before it, look twice more: the API has 0 running tasks, and the database it was read back for in step 4 is still
   the new one. Then the same task with `replay --lost-at <time> --acts <number from check> --by <who>`. The script's own text explains
   when it asks for `--everybody`.
8. A full plan and apply: scaling is back, alarms and daily backups follow the new database. Set the API to 2 tasks if
   scaling has not done it. A deleted test family stays deleted, one phone checks in, and an SOS from a made-up
   phone arrives.

**A rehearsal** uses its own bucket, its own Redis and its own role. The live bucket refuses every other role. If a copy of
the live database did write there, the API says so in the log, and `restore-replay.js ignore` opens it again.

### AI service (production, `base/ai_engine.tf` and `env/ai_engine.tf`)

OSRA's own models run in a private service that only the API can call (ADR-0077). Its subnets have no route to
the internet. It starts only from a pinned image and a pinned release record, and counts as healthy only when
every released language has passed its controls. In this order:

1. Set `ai_engine_enabled = true` in `base/production.tfvars`, then plan and apply base.
2. Copy each archive the release record names to the `ai_release_bucket` output, under the exact key in the record.
3. Publish the image: `gh workflow run ai-engine-publish.yml`. Its summary prints the digest.
4. Set `ai_engine` in `env/production.tfvars` without `approval_sha256`, plan, review and apply. No task serves yet.
5. Prove the release: run the task definition once, in the same subnets and security group, with the command
   `python -m production_scoring`. It prints one JSON line and exits.
6. Get the four reviews and store the approval file, as `services/ai-engine/releases/README.md` describes.
7. Set `approval_sha256`, plan and review. Before the apply, open all four review comments and check who wrote them,
   in which role and for which subject digest. No script does this yet.
8. Apply, then check the task that runs, at the released commit: `aws ecs describe-task-definition --task-definition
   osra-production-ai-engine > engine.json`, then `node scripts/check-production-taskdef.mjs --file engine.json
   --approval approval.json --account <12 digits>`. It fails if the approval names another record or image.

**Changing the release takes two applies.** First add the new configuration to `accepted_config_sha256` and wait
until every old API task is gone. Then change the engine. Going back is the reverse order: engine first, then the API.
The locked gate step that ADR-0077 D2 asks for does not exist yet, so do not change a release before it does.

The endpoints for ECR and logs use private DNS, so the API's own image pulls and logs go through them as well.

### Computers that wait for a command (`env/command_wait.tf`, #2354)

Off unless `api_command_wait_max_open` is set (places per API task; a limit, so Karim agrees the number first).
Set, it adds one target group and one rule per load balancer for `GET /v1/devices/*/commands?wait=1`, so that a
wait of 50 s neither rings the answer-time alarm nor counts as ordinary work. A deployment then takes about 30 s
longer. To stop the waiting at once, without a deployment, run the API image as a one-off task with
`node dist/scripts/command-wait-switch.js off`; to stop it for good, set the number to 0. The production check
(`scripts/check-production-taskdef.mjs`) allows only 0 until the agreed range is written there. An alarm rings when more than 10 computers a minute find
no place for 10 minutes.

### Load balancer to task: plain HTTP inside the VPC (#766 item 4, proposed acceptance)

TLS ends at the ALB (`ELBSecurityPolicy-TLS13-1-2-2021-06`). From the ALB to a task, traffic is HTTP on
port 3000 inside the VPC. **Proposed for acceptance by Ahmed (gate #637) and Karim**, for these reasons:
- The path never leaves the VPC: the tasks are in private subnets with no public address, and the task
  security group accepts port 3000 **only** from the ALB's security group (`env/network.tf`, `api_from_alb`).
  No other host in any network can open that port.
- The ALB does not validate a target's certificate. TLS to the task would add encryption against that same
  in-VPC observer, but not identity. It would also need a certificate inside the image and a code change in
  the API, which the gate's schedule does not allow before the beta.
- **What crosses this hop in clear** (said plainly, #783 review): every request body and response the API
  handles: a child's message text sent for scoring, searches, locations, a parent's password at sign-in,
  tokens. Nothing on this hop is end-to-end encrypted; ADR-0006's vault encrypts excerpts **at rest on the
  server**, not in transit. Reading it would take a foothold inside the VPC on the ALB-to-task path, which the
  two points above are there to prevent.
- Proposed scope: accepted **for the closed beta only**. HTTPS to the task stays on the list as a
  **before-public-launch** item (#637 follow-up).

Revisit when any of these changes: a second service joins the VPC, the ALB is replaced by something that
validates targets, or a reviewer asks for it. Changing it then means an HTTPS listener in the API, the target
group on `HTTPS`, and the security group rule on the new port.

### Backups outside the account (#766 item 5)

Production's database uses its own KMS key (`db_customer_kms_key`), because a backup encrypted with the
AWS-managed `aws/rds` key cannot be copied to another account. AWS Backup takes a daily backup at 05:00 UAE
and keeps it 14 days in production's vault, as the privacy notice promises. **The copy to another account is off today**
(`backup_offsite_copy_enabled = false`). Once it is on, each backup is also copied to `osra-production-copy` in the
**management account** in **eu-west-1** (`org-audit/backup_vault.tf`), deleted there after 14 days too, and the vault
policy forbids deleting it early. Before switching it on, once, in the management account:
`aws organizations enable-aws-service-access --service-principal backup.amazonaws.com` and
`aws backup update-global-settings --global-settings isCrossAccountBackupEnabled=true`.

**Moving the database to its own key replaces it** (`kms_key_id` cannot change in place). Today it is empty, so
that is free, but deletion protection is on and the final snapshot has a fixed name. With Karim's written OK:
(1) `aws rds modify-db-instance --db-instance-identifier osra-production-postgres --no-deletion-protection
--apply-immediately`; (2) plan and apply env from a saved plan that shows exactly one replacement,
`aws_db_instance.main`; Terraform takes the final snapshot `osra-production-postgres-final`; (3) the new
instance comes up with `deletion_protection = true` from the code. Afterwards that snapshot exists, so the
next deliberate destroy would collide with its name: delete it (empty database) or rename it first. The endpoint name
stays the same (same identifier), so DATABASE_URL is unchanged; run the db-admin task again, because the new
database has no `osra_api` role yet.

A scheduled deletion or a disable of this key reaches both alarm addresses (EventBridge rule
`<prefix>-rds-key-danger`), because losing it makes the database and every backup under it unreadable.

**Restore drill:** `AWS_PROFILE=<profile> ./infra/terraform/restore-drill.sh` restores the newest recovery point
into a temporary private instance, waits until it is available, prints what it restored, and deletes it. Its
log is the gate evidence. Run it once before go-live and after any change to the backup plan. A trap deletes
the temporary instance on any exit once the restore job has started, and every wait has a ceiling. The sign-in lasts
one hour and is renewed on the way. The log ends with `deleted`: if it ends with `WARNING`, delete the instance by hand.
`--from-copy` (run with the **management** account's profile) restores the newest off-site copy in
`osra-production-copy` inside the management account, into the isolated drill network `org-audit` creates
there: it is the path that matters if the production account is lost, and the proof that the KMS and vault
policies let a copy be made and read back. Both runs' logs go on #637. The copy vault carries an AWS Backup **Vault Lock in governance mode**
(1 to 90 days), so retention is enforced beyond the vault policy; switching it to compliance mode would make it
permanent after the cooling-off period, so that is Karim's call, not a default.

### Access (#766 item 7)

Owner decision, rationale and runbook: osra-security#27 (private).

- **People** sign in through IAM Identity Center (`org-audit/identity_center.tf`): user, permission set
  `OsraAdministrator` (8-hour sessions), assigned in the management account and osra-production.
  **Order matters:** first, in the console, Settings → Authentication → require MFA at every sign-in and
  require a device to be registered at first sign-in, and post evidence of that setting on #637; **then** apply.
  Without that setting the new user would be an administrator with a password only.
- **The deployer user** (`org-audit/access.tf`): the organisation trail also writes to `/osra/org-trail`
  (90 days); three alarms reach both alarm addresses: use from an unexpected address, any change to that
  user's keys, and that user creating a new IAM principal. An explicit deny stops the deployer user from
  switching any of that monitoring off (trail, its bucket and its Object Lock, log group and filters, alarms,
  topic, keys, the management account's GuardDuty detectors and their alert rules, and its own policies).
  Management-account GuardDuty findings of severity 7+ reach the same two addresses (`guardduty_alerts.tf`;
  us-east-1 findings are forwarded to the home region's event bus first). The same policies narrow the indirect route (not close it; the "new principals" alarm covers the rest, and roles it makes carry a boundary, see role_boundary.tf): the user
  cannot assume any management-account role, create users, sign-in passwords or other users' keys, detach the
  trail at the organisation level, or remove the off-site copy vault's lock or policy. Nothing the agents do needs
  those; production and staging are reached through roles in the member accounts. Changing those resources later is done through Identity Center with MFA; an apply of this
  stack by the deployer user that touches them fails by design.
- **Ahmed's six conditions for the access exception** (#637 comment 6881460052; Karim's OK 14 Nov 23:54 UAE):
  1. *No erasing evidence or backups:* the user's three managed deny policies here, and in osra-production the
     service control policy `osra-agent-cannot-erase-evidence` (`org-audit/agent_guardrails.tf`), which binds
     every principal there except the one role behind Karim's `OsraAdministrator` permission set, so a role the
     agents create there is bound too. Renaming that permission set needs a change of the policy first.
     AWS Backup's own role may still expire recovery points, and no one but Karim may change it or create a role
     under `aws-reserved/`. The policy type must be enabled on the organisation root (checked 15 Nov: enabled).
     RDS deletion protection has no IAM condition key, so deleting the instance, snapshots, automated backups
     and recovery points is denied instead; only the restore drill's `*-restore-drill-*` instance stays deletable.
  2. *No self-escalation:* own keys only, no changes to its own policies, and every role it creates or changes
     here carries `osra-management-role-boundary` (`org-audit/role_boundary.tf`); roles are passed only to
     CloudTrail, EventBridge, Backup and Config; no new identity providers, no new accounts or delegated
     administrators, and no Identity Center writes at all (`sso-directory:*`, every `sso:`/`identitystore:` write
     verb), so the key cannot reset Karim's password or MFA.
  3. *Key age:* AWS Config rule `osra-access-keys-rotated` (100 days) mails both alarm addresses. Claude rotates
     monthly.
  4. *Key store:* `move-agent-key-to-store.sh` (once) moves the key into a Windows DPAPI store under Karim's
     Windows user; the profile reads it through `agent-credential.ps1` (`credential_process`), and
     `rotate-agent-key.sh` writes new keys there and reads the store back, refusing to go on unless it holds the
     new key id. The key is never put in a repository, a CI secret, a cloud
     agent session or a chat.
  5. *Use from outside Karim's network* raises an alarm and blocks nothing.
  6. *Root:* osra-production has no root password, keys or MFA (centralised root management, recovery through
     the management account); the management root has MFA and no access keys. Evidence on #637.
  **Apply order:** org-audit is applied once, at the head that carries all of this (not batch E first: its deny
  would stop this apply adding the boundary to the roles E created). The RDS replacement in batch D is applied
  before, because the policy forbids deleting the old instance afterwards.
  **The organisation stack is applied in named steps.** Nobody applies it whole: a plan of everything stops at
  `whole_stack_reviewed`, which is false. For a change, plan the approved resources with `-target`, check that the
  plan holds only them, get the yes to that file's hash, and apply that file in the owner's session. For a read-only
  trial plan of everything, add `-var whole_stack_reviewed=true` and don't apply it. A whole apply needs its
  full change list approved first.
  The switch stops an ordinary plan or apply of the whole stack, and that is all its test covers. It doesn't
  promise to stop a plan that removes everything (`-destroy`), only refreshes (`-refresh-only`) or names targets.
  Role names that the deployer user manages under other rules (`agent_role_exceptions`) stand only in the private
  tfvars, each with its reason. The default is none.
- `rotate-agent-key.sh` replaces the key without a gap: new key, written to the credentials file, proved,
  then the old one deleted; on any failure before that, the new key is deleted and the file restored.

#### Mac credential tooling (#887, #893; review draft)

Initial access uses an explicit infrastructure-metadata action/resource allowlist, independent deny
ceilings and reviewed entry-role aliases. The draft still requires independent security review and the
approved operating procedure before it can be used. The prepared
policy and scripts are not authorization to create a principal, provision credentials, read a Keychain
item, assume a role or change cloud resources. Keep access off until the reviewed policy, required
controls, independent evidence and the owner's written MFA/apply approval are all in place.

`infra/scripts/agent_credential_mac.py` provides a credential-process helper for one item in the current
macOS user's login Keychain. It does not write a plaintext credentials file. After approval, a profile
uses absolute interpreter/helper paths and the reviewed identity. Credential-process output is consumed
by the AWS CLI; do not run it merely to display or copy credential material. Processes under the same
macOS login share that Keychain access boundary.

Mac phase 1 has no rotation or IAM write grant. Both the Python rotation command and the shell
`--mac` mode refuse before accessing Keychain or AWS. The existing PC script and caller defaults are unchanged. The management boundary keeps its original
unconditional key-creation deny; additional key guards restrict other key management to the PC user's
account-bound own user. These stricter boundary conditions require independent security review.
At the fixed fourteen-day authorization deadline, the scheduled job disables every current Mac-user
key. Renewal requires the owner's separate approved MFA key-creation step and reconciliation of the
protected deadline tag with every installed literal deadline. Rotation never renews authorization.

The local infrastructure preparation includes the reviewed deny/boundary pattern, fixed-deadline
controls, scheduled key disablement and per-user monitoring. No access-key resource is stored in
Terraform state. SourceIdentity is supplied explicitly where the approved caller procedure requires
it; an asserted value is not authentication. Trust and caller setup are reviewed together before role
use, and existing monitoring is retained through that transition. Broader caller integration is a
separate phase from the proposed initial read-only scope.

The scheduled job processes current keys against the protected authorization deadline and emits only
status/count diagnostics. Key deactivation alone is not STS-session revocation. AWS documents
[minute-resolution scheduled rules](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-create-rule-schedule.html),
[temporary-session permission evaluation](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_credentials_temp_control-access_disable-perms.html),
[SourceIdentity behavior](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_credentials_temp_control-access_monitor.html)
and [date-condition variable restrictions](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_variables.html).
The approved operating procedure and private evidence must address the applicable timing and session
requirements; these source files and unit tests do not establish live readiness.

**Off by default.** `mac_agent_enabled` is false, and with it off the stack creates nothing for the Mac agent:
no user, role, function, alarm or policy, and the guards leave out the statements that came with it, as they are
live today. Turning it on is a change of its own, with the owner's written approval.

When it is on, supply the reviewed `mac_phase1_regions` and `mac_phase1_entry_role_names` alias mapping
explicitly; an empty value is refused. The mapping resolves only into the existing configured production account.
The policy grants literal metadata actions for ECS/ECR, RDS infrastructure, ELB/VPC, CloudWatch,
Backup and selected Config/CloudTrail status APIs. Content-returning APIs and broad managed read-only
policies are excluded. No download-bucket grant or general data-read grant is included.

The owner creates the initial principal and first key only through the approved console/MFA procedure.
Import that existing principal into the reviewed infrastructure state before any apply; Terraform does
not create or store a key. The production mapping and current role trust must be independently reviewed
before any role use. The emitted trust statements are review material, not an applied trust change.

Keep account/resource mappings, trusted network details, policy-simulator results, reviewed scope,
current-head approvals and runtime evidence in the private security review. Public documentation must
not contain credentials, private identifiers or security-gap investigation details.

Fake-only checks use no AWS or Keychain access:

```sh
python3 -B -m unittest discover -s infra/terraform/org-audit/tests -p 'test_agent_*.py'
bash -n infra/terraform/rotate-agent-key.sh
```

Terraform must be on PATH for the provider-free source-policy rows. The org-audit `.tftest.hcl`
suite uses mocked AWS/archive providers; its plan-only checks and `terraform validate` are offline
configuration evidence, not cloud enforcement or an independent security sign-off. Keep provider
lock-file changes reviewable with the code. No production plan/apply is part of these local checks.

### Production cost (estimate, on-demand list prices in `eu-central-1`, 730 h/month)

| Item | Basis | US$/month |
|---|---|---:|
| NAT gateways | 2 × hourly + light data processing | ~79 |
| Fargate (ARM) | 2 tasks × (1 vCPU + 2 GiB) | ~66 |
| RDS PostgreSQL | `db.t4g.small` Multi-AZ + 50 GB gp3 × 2 | ~68 |
| ElastiCache | 2 × `cache.t4g.micro` | ~28 |
| Load balancer | hourly + light LCU | ~26 |
| Public IPv4 | 2 ALB + 2 NAT addresses | ~15 |
| WAF | web ACL + 5 rules + requests | ~11 |
| CloudWatch | 12 alarms + ~5 GB logs | ~5 |
| Secrets, Route 53, ECR, S3 state | | ~4 |
| GuardDuty | production (trail, flow, DNS, RDS login, S3 data) + management account in 2 regions, light volume | ~10–15 |
| VPC flow logs + WAF logs | ~5 GB/month delivered to S3 and CloudWatch | ~4 |
| KMS keys | ~6 customer keys × US$1 + requests | ~6–7 |
| CloudTrail copy in CloudWatch | organisation trail management events to the access-alarm log group (batch E) | ~2–4 |
| Backups | daily RDS backups; the copy to the management account's vault is off today (batch D) | ~5–8 |
| AWS Config | management account, IAM users only, one rule | <1 |
| **Total** | at minimum scale (2 tasks) | **~US$330–340** |

With `closed_exit`: NAT gateways −83, public addresses +7, exit tasks +21, endpoints for secrets and mail +35, so about
US$20 a month less. Each extra API task adds ~US$33/month. Data out to the internet beyond 100 GB/month, taxes and AWS Support are
excluded. The audit and security lines (GuardDuty to backups) were added with the #766 hardening and raise the
~US$300 first estimate by ~US$30–40. **This is an estimate, not a quote**; the budget alarm at US$400 is the real check.

## Cost (staging)

Rough **US$0.19/hour** for `env` at the defaults, on-demand list prices in `eu-north-1` — about
**US$1.55 for an 8-hour session** (the line items below add up to 0.194; `up.sh` prints 1.52 because
it multiplies the rounded 0.19). The per-item figures were quoted from the previous region's price
list before the move to Stockholm on 2026-10-22 and have not been re-quoted for `eu-north-1`, so read
the total as an order of magnitude, not a Stockholm price. `base` is roughly **US$2.40/month** (ECR, five
secrets, the log group) and is always on. The certificate costs nothing while attached to the ALB.
Excludes free-tier credits, AWS Support, taxes and unpredictable data transfer. **This is an estimate,
not a quote.**

| Item | Basis | US$/hour |
|---|---|---:|
| Fargate | 2 tasks × (0.5 vCPU + 1 GiB) | ~0.056 |
| RDS instance | `db.t4g.micro`, single-AZ | ~0.019 |
| RDS storage | 20 GB gp3, single-AZ | ~0.003 |
| NAT gateway | 1 gateway + light data processing | ~0.053 |
| Application load balancer | hourly + light LCU usage | ~0.030 |
| Public IPv4 addresses | 2 ALB + 1 NAT EIP × ~0.005 | ~0.015 |
| ElastiCache | 1 × `cache.t4g.micro` | ~0.018 |
| **Total (`env`)** | | **~0.19** (0.194) |

Cost levers, in order of size: Multi-AZ RDS adds ~US$0.019/h and is off because a test run gains
nothing from a standby; a second NAT would add ~US$0.053/h; Fargate Spot would cut compute ~70% but
is not used for a service that should stay predictable.

## Destroy

`down.sh`, or by hand:

```bash
terraform -chdir=infra/terraform/env destroy
```

RDS deletion protection is **off**, no final snapshot is taken, and the database is lost — this is
what makes `up`/`down` routine. Base resources (ECR images, secrets, certificate, IAM, logs) stay.
`down.sh` prints the elapsed session time and the estimated spend, and refuses to run when `env` was
never applied.

Destroying `base` is a separate, deliberate act (`terraform -chdir=infra/terraform/base destroy`);
not needed for routine staging.

## Operational notes and deviations

- **Nothing in Terraform manages registry replication.** The hand-made ECR replication rule that sent the first
  published image from `eu-north-1` back into `me-central-1` was removed on 2026-10-22 (#258); the repository in the
  UAE was deleted with it. If a replication rule reappears, it was made by hand — `aws ecr describe-registry`
  is the check, and ADR-0030 is the reason it must not.
- **`env` reads `domain_name` and `hosted_zone_id` from base's state**, so a base applied before that
  output existed must be re-applied before `env` can even plan — `up.sh` applies base first, which is
  why the routine path needs no extra step.
- **Single NAT and a single cache node** trade availability for cost. ADR-0028's 99.9% target applies
  to production; a production per-region stack should use one NAT per AZ and a cache replica.
- **Multi-AZ is off** (`db_multi_az = false`). Production **must** set it true; ADR-0028 requires a
  standby. Staging turns it off because it is the slowest part of an apply and buys a test run
  nothing.
- **Database password:** `random_password` + our own `DATABASE_URL` secret is used instead of
  `manage_master_user_password`. Prisma needs one connection string, and composing it from an
  RDS-managed secret would read the password back into Terraform state anyway. It never appears in a
  committed file or the task definition, but it does live in state (as `random_password` and the
  secret version); the state bucket is encrypted and private for that reason.
- **A per-session password means a per-session `DATABASE_URL`.** That is why env owns the
  `DATABASE_URL` secret *version* while base owns the container: the value embeds the new RDS
  endpoint every time `up` runs.
- **Secrets encryption** uses the AWS-managed `aws/secretsmanager` key, not a customer-managed KMS
  key. A CMK is an easy later hardening step.
- **Email:** ADR-0028 mentions SES, but `services/api` sends through Resend
  (`services/api/src/lib/email/index.ts`). No SES resource is created; add `RESEND_API_KEY` as a
  secret when email is enabled. With no key, the API logs a warning and does not send.
- **Not included:** push credentials (`FCM_SERVICE_ACCOUNT_JSON`, APNs), `INTERNAL_HMAC_SECRET` for
  the AI engine, monitoring/alarms, a status page, and the AI engine itself.
- **Job schedulers** run in both API tasks. Digest rows and cache `SET NX` claims make that safe;
  leave `JOBS_ENABLED` unset unless an external scheduler owns the jobs.
- `CORS_ORIGIN` is unset by default, which makes the API reflect any origin. Set it via
  `cors_origin` once the parent web app has a stable origin.

## Checks

```bash
terraform -chdir=infra/terraform/base fmt -check -recursive
terraform -chdir=infra/terraform/base init -backend=false
terraform -chdir=infra/terraform/base validate
terraform -chdir=infra/terraform/env  fmt -check -recursive
terraform -chdir=infra/terraform/env  init -backend=false
terraform -chdir=infra/terraform/env  validate
terraform -chdir=infra/terraform/base plan
terraform -chdir=infra/terraform/env  plan   # needs base applied: env reads its outputs
```

The first six lines are what `.github/workflows/terraform.yml` runs on every pull request that
touches `infra/terraform/**`: `fmt -check -recursive`, then `init -backend=false` and `validate` in
each stack, with no AWS credentials and no `plan`. `init -backend=false` reads neither the S3 state
nor the remote-state outputs, so the check is the same on a laptop and on a runner.

`fmt` and `validate` need no credentials; a plain `init` and `plan` do. `env plan` fails with
`Unable to find remote state` until base has been applied at least once — that is the split working
as designed, not a fault in env.
