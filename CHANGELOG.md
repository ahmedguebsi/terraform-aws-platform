# Changelog

All notable changes to this project are documented here.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

Nothing yet.

## [1.0.0] - 2026-08-06

First release.

### Added

**Modules**

- `vpc` — three tiers across N AZs, NAT (single or per-AZ), flow logs, S3
  gateway endpoint, optional interface endpoints, default security group
  stripped of every rule.
- `security` — every security group and tier-to-tier rule in one place, all
  referencing security groups rather than CIDRs.
- `storage` — artifacts and ALB access log buckets, public access blocked, ACLs
  disabled, TLS enforced by policy, lifecycle transitions and expiry.
- `alb` — load balancer, target group, HTTPS listener with HTTP→301 redirect,
  `drop_invalid_header_fields`, access logs.
- `compute` — launch template with IMDSv2 required, ASG with ELB health checks
  and rolling instance refresh, CPU target tracking, SSM instead of SSH.
- `database` — RDS PostgreSQL with Multi-AZ, encryption, enforced TLS, slow query
  logging, Secrets Manager credentials, Enhanced Monitoring.
- `observability` — log groups, error metric filter, nine alarms each choosing
  `treat_missing_data` explicitly, dashboard, encrypted SNS topic.
- `platform` — composition root, so environments are thin.

**Environments** — dev, staging and prod, each a backend block, a provider, one
module call and a tfvars file. Staging matches production structurally and
differs only in scale.

**Bootstrap** — S3 state backend with KMS encryption, versioning and
`prevent_destroy`, plus separate read-only plan and branch-restricted apply
GitHub OIDC roles.

**Testing** — 104 native `terraform test` assertions using `mock_provider`.
Entirely offline: no credentials, no AWS calls, nothing created, so the full
suite runs on a fork's pull request.

**CI/CD** — offline validate/lint/security on every push; automatic plan with a
PR comment; manual `workflow_dispatch` apply gated on a GitHub Environment
reviewer and a typed confirmation.

### Design decisions

- **Terraform >= 1.10**, narrowing the 1.9 baseline deliberately. 1.10 added
  native S3 state locking, which removes the DynamoDB lock table entirely — one
  fewer resource, one fewer service that must be reachable for an apply, and one
  fewer thing to drift.
- **Database subnets have no route off the VPC.** Not a NAT-less private subnet;
  no default route at all. A compromised database cannot exfiltrate because
  there is no path, which is stronger than a security group rule that is one
  careless edit from being wrong.
- **All security groups in one module.** Rules describe relationships between
  tiers; splitting them across the ALB and compute modules creates a dependency
  cycle Terraform cannot resolve.
- **One composition root, three thin environments** — chosen over three copies of
  ~150 lines of identical wiring, because the failure mode of duplication is
  staging silently drifting from production.
- **Every alarm chooses `treat_missing_data`.** CloudWatch's default sends an
  alarm to INSUFFICIENT_DATA when its metric stops arriving, so the worst failure
  is the one that pages nobody.

### Fixed during development

Recorded because the reasoning is the useful part.

- **`count` depending on another module's output.** Both `observability` (alarm
  groups) and `compute` (the artifacts policy) derived `count` from an ARN passed
  by a sibling module. Those are unknown at plan time, and Terraform refuses the
  entire plan with *"The `count` value depends on resource attributes that cannot
  be determined until apply"*. This would have failed the **first**
  `terraform plan` on any new environment. Replaced with explicit boolean flags
  the caller sets as literals. Caught by the composition tests; every
  module-level test passed straight through it, because module tests pass
  literals.
- **Guards moved from `precondition` to cross-variable `validation`.** A
  precondition loses the race against a policy document interpolating
  `"${null}/*"`, so the operator saw a confusing template error instead of the
  written message. Variable validation runs before any resource is evaluated.
- **Eight dead variables and data sources** removed after tflint flagged them.
- **HCL conditional type mismatch** in the dashboard widget assembly: a
  three-element tuple and an empty one are different types, so `cond ? [...] : []`
  fails to typecheck. Replaced with `slice()`, which returns the same type
  regardless of length.
- **Shared provider plugin cache.** Without `TF_PLUGIN_CACHE_DIR`, a full run of
  the test script downloads the ~700MB AWS provider eleven times.

### Known limitations

- Single region. Multi-region is a different architecture, not a variable.
- No CloudFront, WAF or Route 53 records. `alb_dns_name` and `alb_zone_id` are
  exported for you to point an alias at.
- The CI apply role holds `PowerUserAccess` plus scoped IAM with an explicit deny
  on self-escalation — not least privilege. See `SECURITY.md` for why that is a
  documented choice.
- **Never applied against a real AWS account.** Every configuration validates and
  all 104 tests pass offline, but `terraform apply` has not run in this
  repository's history.

[Unreleased]: https://github.com/example/terraform-aws-platform/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/example/terraform-aws-platform/releases/tag/v1.0.0
