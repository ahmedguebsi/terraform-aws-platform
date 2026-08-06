# Bootstrap

Creates the S3 bucket that every other configuration in this repository uses as
its Terraform backend, plus the GitHub Actions OIDC roles.

**Run this once per AWS account, before anything else.**

## The chicken-and-egg problem

Every environment stores state in a bucket. This configuration *creates* that
bucket, so on its first apply the bucket does not exist yet and it cannot use
it. There is no way around that; the only question is how you handle the
resulting local state file.

Three options, in the order most teams should consider them:

**1. Migrate this state into the bucket it created (recommended).**

```bash
terraform init
terraform apply

# The bucket now exists. Point this configuration at it.
cat > backend.tf <<EOF
terraform {
  backend "s3" {
    bucket       = "$(terraform output -raw state_bucket)"
    key          = "bootstrap/terraform.tfstate"
    region       = "$(terraform output -raw aws_region)"
    encrypt      = true
    use_lockfile = true
  }
}
EOF

terraform init -migrate-state
rm terraform.tfstate terraform.tfstate.backup
```

Self-hosting works because the bucket has `prevent_destroy = true` — you cannot
delete the bucket out from under its own state.

**2. Keep the local state file, stored securely.** Simple, but it lives on one
person's laptop. Acceptable for a solo project, a liability for a team.

**3. Discard it and re-import if ever needed.** These resources change perhaps
once a year. If state is lost, `terraform import` the bucket, key and roles.
Viable, but you lose drift detection in the meantime.

> Do **not** commit `terraform.tfstate` from this directory. It contains the KMS
> key ARN and role ARNs — not secrets exactly, but state files are not documents
> and `.gitignore` already excludes them.

## Usage

```bash
cd bootstrap
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

With overrides:

```bash
terraform apply \
  -var 'project=acme' \
  -var 'aws_region=eu-west-1' \
  -var 'github_repository=acme/infrastructure' \
  -var 'github_deploy_branches=["main"]'
```

## What it creates

| Resource | Why |
| --- | --- |
| S3 bucket | Remote state. Versioned, KMS-encrypted, public access blocked, TLS-only, `prevent_destroy`. |
| KMS key + alias | Encrypts state. State contains every value Terraform knows, including database passwords. A customer-managed key gives a CloudTrail audit trail of decrypts and a revocation lever. |
| Lifecycle rules | Expires superseded state versions after 90 days, keeping the last 10 regardless. Aborts stalled multipart uploads. |
| Bucket policy | Denies non-TLS requests and non-KMS uploads. |
| OIDC provider | Lets GitHub Actions get short-lived AWS credentials with no stored access key. |
| `*-gha-plan` role | Read-only. Assumable from **any** branch or PR — a fork can render a plan and nothing else. |
| `*-gha-apply` role | Mutating. Assumable **only** from the configured deploy branches, with an explicit deny on modifying its own permissions. |

No DynamoDB table: Terraform 1.10+ locks natively against S3 via
`use_lockfile`. See `versions.tf`.

## After applying

```bash
terraform output backend_configuration   # paste into environments/*/backend.tf
terraform output github_actions_secrets  # set as GitHub repository variables
```

Then set these as **repository variables** (not secrets — role ARNs are not
sensitive, and variables are visible in logs which helps debugging):

| Variable | From |
| --- | --- |
| `AWS_REGION` | `aws_region` output |
| `AWS_PLAN_ROLE_ARN` | `github_plan_role_arn` |
| `AWS_APPLY_ROLE_ARN` | `github_apply_role_arn` |
| `TF_STATE_BUCKET` | `state_bucket` |

## Teardown

Deliberately awkward. `prevent_destroy` on the bucket means `terraform destroy`
fails until you remove that lifecycle block in a reviewed commit — which is the
intent. Destroy every environment first; a state bucket deleted while
environments still exist orphans real infrastructure with no record of it.

```bash
# Only after every environment is destroyed:
#   1. remove the prevent_destroy block from main.tf
#   2. empty the bucket (versioned buckets refuse deletion while objects remain)
#   3. terraform destroy
```

The KMS key enters a 30-day deletion window rather than being destroyed, so
state encrypted with it stays readable if you change your mind.

## A note on the apply role's permissions

It holds `PowerUserAccess` plus IAM permissions scoped to `${project}-*`, with
an explicit `Deny` on modifying its own or the plan role's policies.

That deny matters. `PowerUserAccess` plus unrestricted IAM is a privilege
escalation path — a compromised workflow could attach `AdministratorAccess` to
itself. The deny closes it.

For a hardened account, replace `PowerUserAccess` with a policy scoped to the
services these modules actually touch. It is not done here because a
hand-written least-privilege policy that nobody maintains drifts into being
subtly wrong, and wrong-but-trusted is worse than broad-but-honest.
