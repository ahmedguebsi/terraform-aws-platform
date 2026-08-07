# Deployment

## Prerequisites

- Terraform **>= 1.10**
- AWS credentials with permission to create IAM roles, S3 buckets and a KMS key
- An ACM certificate in the target region for staging and production

```bash
terraform version   # must be >= 1.10
aws sts get-caller-identity
```

## Step 1 — bootstrap, once per account

This creates the S3 state bucket every other configuration uses, plus the GitHub
OIDC roles. It is the chicken-and-egg step: it cannot store its own state in the
bucket it is creating.

```bash
make bootstrap
```

Or directly, with overrides:

```bash
cd bootstrap
terraform init
terraform apply \
  -var 'project=acme' \
  -var 'aws_region=eu-west-1' \
  -var 'github_repository=acme/infrastructure'
```

Then decide what to do with the local state file — see
[bootstrap/README.md](../bootstrap/README.md). The recommended path is migrating
it into the bucket it just created, which works because the bucket carries
`prevent_destroy`.

## Step 2 — wire an environment to the backend

The `bucket` value embeds an account id, so it is supplied at init time rather
than committed:

```bash
make backend-config ENV=dev   # writes environments/dev/backend.hcl
make init ENV=dev
```

`backend.hcl` is gitignored. `backend.hcl.example` shows the shape.

## Step 3 — plan and apply

```bash
make plan ENV=dev     # writes environments/dev/tfplan
make apply ENV=dev    # applies THAT plan, then deletes it
```

`make apply` refuses to run without a saved plan, and applies the saved plan
rather than `-auto-approve`. The distinction matters: a saved plan is exactly
what was reviewed, whereas a fresh apply re-plans against whatever the world
looks like now — which may have changed since the review.

Order matters on a first deploy: **dev → staging → prod.** Each environment is
independent state, so nothing forces this, but discovering a module bug in
production is an avoidable way to discover it.

## Configuring an environment

Copy the example and edit:

```bash
cp environments/prod/terraform.tfvars.example environments/prod/terraform.tfvars
```

Production requires a certificate. `enforce_https = true` means a null
`certificate_arn` fails the plan rather than silently deploying a plaintext load
balancer:

```hcl
certificate_arn = "arn:aws:acm:eu-west-1:123456789012:certificate/..."
ingress_cidrs   = ["0.0.0.0/0"]
alarm_email_addresses = ["oncall@example.com"]
```

`terraform.tfvars` is gitignored — it routinely holds account ids and certificate
ARNs.

## GitHub Actions

Set these as **repository variables** (not secrets — role ARNs are not sensitive,
and variables appear in logs, which helps debugging):

| Variable | From |
| --- | --- |
| `AWS_REGION` | `terraform output aws_region` in bootstrap |
| `AWS_PLAN_ROLE_ARN` | `terraform output github_plan_role_arn` |
| `AWS_APPLY_ROLE_ARN` | `terraform output github_apply_role_arn` |
| `TF_STATE_BUCKET` | `terraform output state_bucket` |

```bash
cd bootstrap && terraform output github_actions_secrets
```

Then create GitHub **Environments** named `dev`, `staging` and `prod`, and add a
required reviewer to staging and prod. That approval gate is the real control on
`apply.yml`; nothing in the workflow file can substitute for it.

### Why there is no auto-apply on merge

`apply.yml` is `workflow_dispatch` only, and additionally requires typing the
environment name to confirm.

Auto-applying on merge is defensible for a mature team with strong tests. It is a
poor default: the blast radius of a wrong plan is an entire environment, and the
person who merged is frequently not watching. The friction is the point.

The `plan` job in `ci.yml` runs automatically on every PR and comments the plan,
so review still happens against real output.

### Fork safety

The plan job is skipped for pull requests from forks (they cannot access
repository variables or OIDC anyway). Everything in `validate`, `lint` and
`security` runs entirely offline with no credentials, so a fork's PR still gets
the full correctness gate.

The **plan role** is read-only and assumable from any branch. The **apply role**
uses `StringEquals` on the exact OIDC subject, restricted to the configured
deploy branches, so a pull request cannot assume it regardless of what a
contributor writes in a workflow file.

## Rollout to a new environment

1. `make test` — 104 offline assertions, no credentials.
2. `make plan ENV=<env>` and **read it**. Look specifically for:
   - resources being *destroyed* that you did not expect
   - the ALB, ASG or RDS being replaced rather than updated
   - `known after apply` on anything that should be stable
3. Apply.
4. Verify the things that fail silently:

```bash
# The ALB has healthy targets
aws elbv2 describe-target-health --target-group-arn "$(cd environments/dev && terraform output -raw target_group_arn 2>/dev/null)"

# Access logs are actually being delivered -- a prefix mismatch fails silently
aws s3 ls "s3://$(cd environments/dev && terraform output -raw logs_bucket)/alb/" --recursive | head

# The SNS email subscription was confirmed. Terraform cannot click the link,
# so an unconfirmed subscription receives nothing.
aws sns list-subscriptions-by-topic \
  --topic-arn "$(cd environments/dev && terraform output -raw alarm_topic_arn)" \
  --query 'Subscriptions[].[Endpoint,SubscriptionArn]' --output table

# Alarms are not stuck in INSUFFICIENT_DATA
aws cloudwatch describe-alarms --alarm-name-prefix platform-dev \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```

## Updating

Module changes propagate to every environment. Plan all three before merging:

```bash
for env in dev staging prod; do make plan ENV=$env; done
```

Changes that force replacement are worth calling out in review:

| Change | Effect |
| --- | --- |
| VPC CIDR | Replaces the VPC and everything in it. Effectively a rebuild. |
| Subnet CIDRs or AZ count | Replaces subnets, which replaces the ASG and RDS |
| RDS `engine_version` major | In-place upgrade, but with downtime and no automatic rollback |
| RDS `identifier` | **Replaces the database.** Data loss unless restored from snapshot. |
| Launch template attributes | Rolling instance refresh — safe, but watch it complete |

## Rollback

Terraform has no `rollback` command. The mechanism is git plus a re-apply.

```bash
git revert <commit>
make plan ENV=prod    # confirm it reverses what you expect
make apply ENV=prod
```

**This does not work for data.** Reverting a commit that dropped a database
recreates an empty one. Restore from the automated backup or the final snapshot
instead:

```bash
aws rds describe-db-snapshots --db-instance-identifier platform-prod \
  --query 'DBSnapshots[-1].DBSnapshotIdentifier'
```

For state corruption rather than a bad config, the state bucket is versioned:

```bash
aws s3api list-object-versions --bucket <state-bucket> --prefix prod/terraform.tfstate
aws s3api get-object --bucket <state-bucket> --key prod/terraform.tfstate \
  --version-id <previous> restored.tfstate
```

That versioning is why `bootstrap` sets 90-day retention with a floor of the last
10 versions.

## Destroying

```bash
make destroy ENV=dev      # works
make destroy ENV=prod     # refuses
```

Production refuses at three layers, by design:

1. The Makefile target rejects `ENV=prod` outright.
2. The ALB and RDS carry `deletion_protection = true`.
3. The state bucket carries `prevent_destroy`.

Unblocking any of them requires a reviewed commit. Destroy every environment
before the bootstrap state bucket — deleting the bucket while environments still
exist orphans real infrastructure with no record of it.

## Cost

See [cost.md](cost.md). The short version: dev is roughly $60/month, production
roughly $400/month, and the largest single lever is `single_nat_gateway`
(~$33/month per gateway plus per-GB processing).

Stop paying for a dev environment overnight:

```bash
make destroy ENV=dev
```

It rebuilds in about 15 minutes, most of which is RDS.
