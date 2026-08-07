# Security Policy

## Reporting a vulnerability

Do **not** open a public issue.

Email **ahmed.guebsi@enis.tn** with `[SECURITY]` in the subject, or use GitHub's
private vulnerability reporting.

Acknowledgement within 72 hours, assessment within 7 days. You will be credited
in the advisory unless you prefer otherwise.

## Threat model

This repository defines infrastructure. The realistic threats are a
misconfiguration that exposes data, a compromised CI pipeline that mutates
production, and credential leakage through state.

| Threat | Mitigation |
| --- | --- |
| Data exfiltration from a compromised database | Database subnets have **no route off the VPC**. Database SG has **no egress rules**. Two independent controls. |
| Instance credential theft via SSRF | **IMDSv2 required** (`http_tokens = "required"`), hop limit 1. This is the mechanism behind the 2019 Capital One breach. |
| Lateral movement from the load balancer | ALB egress is scoped to the app SG on one port, not the AWS default allow-all. |
| Public exposure of application instances | Instances are in private subnets; `map_public_ip_on_launch = false`; the only ingress path is from the ALB security group. |
| Public S3 objects | All four public-access-block flags set on every bucket, ACLs disabled (`BucketOwnerEnforced`), TLS enforced by bucket policy. |
| Public RDS | `publicly_accessible = false`, hardcoded. Subnets have no internet route regardless. |
| Plaintext traffic | ALB enforces TLS 1.2+ and 301-redirects HTTP. RDS sets `rds.force_ssl = 1`, so the database itself refuses plaintext. |
| HTTP request smuggling | `drop_invalid_header_fields = true` on the ALB (AWS defaults it off). |
| SSH key sprawl and unpatched bastions | No SSH key on the launch template. SSM Session Manager gives audited access with no inbound port. A bastion is opt-in and refuses `0.0.0.0/0`. |
| Compromised CI mutating production | Separate read-only plan and apply roles. The apply role uses `StringEquals` on the exact OIDC subject, so a pull request cannot assume it. |
| CI privilege escalation | Explicit `Deny` on the apply role modifying its own or the plan role's policies. |
| Long-lived AWS keys leaking | None exist. GitHub OIDC issues short-lived credentials per workflow run. |
| Accidental destruction | `prevent_destroy` on the state bucket; `deletion_protection` on the ALB and RDS in staging and prod; the Makefile refuses `destroy ENV=prod`. |
| Unrestricted default security group | Every rule revoked. Anything landing in it has no connectivity rather than unrestricted connectivity. |
| Losing forensic data | VPC flow logs on by default with `traffic_type = ALL`; ALB access logs to S3; RDS `postgresql` logs to CloudWatch. None of these can be obtained retroactively. |

## Secrets and state

**Terraform state contains the RDS master password.** This is not avoidable
while Terraform generates it — state records every attribute of every resource.
Being explicit about that rather than implying otherwise:

- The state bucket is **KMS-encrypted** with a customer-managed key, giving a
  CloudTrail audit trail of every decrypt and a revocation lever.
- The bucket is **versioned**, **public-access-blocked**, and its policy denies
  non-TLS requests and non-KMS uploads.
- State is **never committed**; `.gitignore` excludes `*.tfstate`, `*.tfvars`,
  `*.tfplan` and `backend.hcl`.
- The password is deliberately **not** a module output. A sensitive output is
  still retrievable with `terraform output -raw`, which invites it into shell
  history and CI logs. Consumers read Secrets Manager via `secret_arn`.

The alternative — `manage_master_user_password = true`, letting RDS own the
secret so it never enters state — is genuinely better on that one axis. It is
not used here because reading or rotating it then requires the RDS API rather
than a plain Secrets Manager lookup, which complicates every consumer. Both are
defensible; this one is documented rather than accidental.

## CI/CD IAM design

Two roles, and the split is the important part:

| | Plan role | Apply role |
| --- | --- | --- |
| Permissions | `ReadOnlyAccess` + state object access | `PowerUserAccess` + scoped IAM |
| Assumable from | **Any** branch or PR (`StringLike`) | **Only** deploy branches (`StringEquals`) |
| Purpose | Render a plan for review | Mutate infrastructure |

Collapsing these into one role is the most common mistake in this pattern: it
means any workflow a contributor can trigger holds write access to production.

`StringEquals` on the apply role's subject matters. A pull request's OIDC subject
is `repo:owner/name:pull_request`, which cannot match
`repo:owner/name:ref:refs/heads/main` under an exact comparison, no matter what a
contributor writes in a workflow file.

### Why the apply role is not least privilege

It holds `PowerUserAccess` plus IAM permissions scoped to `${project}-*`, with an
explicit `Deny` on modifying its own or the plan role's policies.

That deny is load-bearing. `PowerUserAccess` plus unrestricted IAM is a privilege
escalation path — a compromised workflow could attach `AdministratorAccess` to
itself. The deny closes it.

A hand-written least-privilege policy would be better, and is the right thing for
a hardened account. It is not the default here because such a policy that nobody
maintains drifts into being subtly wrong, and **wrong-but-trusted is worse than
broad-but-honest**. Replacing it is a documented next step, not an oversight.

## Known accepted risks

Stated plainly, because a threat model that lists only mitigations is marketing.

- **`ingress_cidrs` defaults to `0.0.0.0/0`.** Correct for a public web tier,
  wrong for an internal service. Narrow it. Staging in particular usually holds
  production-like data with less scrutiny, which makes an internet-facing staging
  environment a route into production.
- **No WAF or CloudFront.** The ALB is the edge. There is no rate limiting, bot
  protection or managed rule set. Both belong in front of this and are out of
  scope.
- **No GuardDuty, Config or Security Hub.** Account-level services that belong in
  a landing zone, not a workload repository.
- **Flow logs go to CloudWatch, not S3.** Simpler and queryable with Logs
  Insights; more expensive at high volume, and not directly Athena-queryable.
- **The dev environment is deliberately weaker.** No HTTPS enforcement, no
  deletion protection, `force_destroy` on buckets, 1-day backups. That is the
  point of a disposable environment — but do not put real data in it.
- **Never applied against a real AWS account.** Every configuration validates and
  104 tests pass offline, but `terraform apply` has not run in this repository's
  history. A first apply may surface IAM permission gaps, quotas, or service
  behaviour that a schema-level mock cannot model.

## Verifying a deployment

```bash
# No security group open to the world on anything but 80/443
aws ec2 describe-security-groups --filters Name=vpc-id,Values=<vpc-id> \
  --query 'SecurityGroups[].IpPermissions[?contains(IpRanges[].CidrIp, `0.0.0.0/0`)]'

# RDS is not public
aws rds describe-db-instances --db-instance-identifier <id> \
  --query 'DBInstances[].[PubliclyAccessible,StorageEncrypted]'

# IMDSv2 is required on every instance
aws ec2 describe-instances --filters Name=vpc-id,Values=<vpc-id> \
  --query 'Reservations[].Instances[].[InstanceId,MetadataOptions.HttpTokens]' --output table

# No bucket is public
aws s3api get-public-access-block --bucket <bucket>

# The database route table has no default route
aws ec2 describe-route-tables --route-table-ids <db-rtb> \
  --query 'RouteTables[].Routes[?DestinationCidrBlock==`0.0.0.0/0`]'
```

## Scanning

CI runs Trivy (misconfiguration) and Gitleaks (secrets) on every push. Trivy is
set to report rather than fail, because it flags several things this repository
does deliberately — findings go to the Security tab for triage rather than
training people to ignore a red X.

Locally:

```bash
make security          # trivy config
make lint              # tflint
checkov -d .           # optional, different rule set
```

## Supported versions

| Version | Supported |
| --- | --- |
| main | Yes |

## Scope

**In scope:** any configuration that exposes data or credentials, IAM privilege
escalation, network paths that bypass the tier separation, CI pipeline
compromise, secrets reaching logs or state in a way not documented above.

**Out of scope:** the accepted risks listed above; vulnerabilities in Terraform
or the AWS provider (report upstream); AWS service vulnerabilities (report to
AWS); the dev environment being weaker than production.
