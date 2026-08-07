# Terraform AWS Platform

Production-grade AWS infrastructure: a three-tier VPC, ALB, Auto Scaling group,
RDS PostgreSQL, S3, CloudWatch and IAM — composed from eight modules across
three environments, with **104 offline tests**.

[![CI](https://github.com/example/terraform-aws-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/example/terraform-aws-platform/actions/workflows/ci.yml)
[![Terraform 1.10+](https://img.shields.io/badge/terraform-1.10%2B-purple.svg)](https://developer.hashicorp.com/terraform)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

---

## What it builds

```
                          Internet
                             │
                    ┌────────▼────────┐
      public  ──────┤   ALB  :443     │   HTTPS, HTTP→301, WAF-ready
      subnets       │   NAT gateways  │   access logs → S3
                    └────────┬────────┘
                             │  only the ALB SG may reach the app SG
                    ┌────────▼────────┐
      private ──────┤  ASG  (2-12)    │   IMDSv2 required, no SSH key,
      subnets       │  Amazon Linux   │   SSM Session Manager, ELB health checks
                    └────────┬────────┘
                             │  only the app SG may reach the database SG
                    ┌────────▼────────┐
      database ─────┤  RDS Postgres   │   Multi-AZ, encrypted, TLS enforced,
      subnets       │  Multi-AZ       │   NO ROUTE OFF THE VPC AT ALL
                    └─────────────────┘
```

## Quick start

```bash
# once per AWS account -- creates the state bucket and CI roles
make bootstrap

# then per environment
make backend-config ENV=dev
make init  ENV=dev
make plan  ENV=dev
make apply ENV=dev
```

Everything below runs with **no AWS credentials and creates nothing**:

```bash
make test      # fmt + validate + 104 terraform test assertions
make lint      # tflint
make security  # trivy
```

## The decisions worth defending

### Database subnets have no route off the VPC

Not a NAT-less private subnet — *no default route at all*. A compromised
database instance cannot reach the internet because there is no path, which is a
stronger guarantee than a security group rule that is one careless edit from
being wrong. Egress is additionally denied at the security group, so it is
defence in depth rather than a single control.

### Security groups reference groups, never CIDRs

Every tier-to-tier rule uses `referenced_security_group_id`. Instances come and
go under an ASG, so a CIDR rule is either too broad (the whole subnet, including
whatever else lands there) or immediately stale.

All security groups live in one module. That is deliberate: rules describe
*relationships between tiers*, and splitting them across the ALB and compute
modules creates a dependency cycle Terraform cannot resolve.

### No DynamoDB lock table

Terraform 1.10 added native S3 locking (`use_lockfile`). That removes an entire
resource to create, tag, monitor and pay for, plus a second service that must be
reachable for any apply. This repository requires **1.10+** for that reason —
narrowing the stated 1.9 baseline, deliberately.

### `count` never depends on another module's output

Found the hard way. `count = var.some_arn != null ? 1 : 0` reads well and is
correct — right up until that ARN comes from a sibling module, where it is
unknown at plan time and Terraform refuses the entire plan:

```
The "count" value depends on resource attributes that cannot be determined
until apply
```

The caller always knows at plan time whether it is creating the thing, so the
decision lives in an explicit boolean it sets as a literal. Guarded by
cross-variable `validation` (Terraform 1.9+) rather than a resource
`precondition`, because validation runs *before* resources — a precondition
loses the race against a null being interpolated into a policy ARN.

### One composition root, three thin environments

`modules/platform` wires the seven building blocks together. `environments/*`
are a backend block, a provider, one module call and a tfvars file.

The alternative — each environment calling the modules directly — is more
explicit and duplicates ~150 lines three times. The failure mode is specific:
someone changes production and forgets staging, so the environment you test in
stops resembling the one you ship to. The cost is one extra hop when reading.

### Alarms always set `treat_missing_data`

CloudWatch defaults to `missing`, which sends an alarm to INSUFFICIENT_DATA —
*not* ALARM — when its metric stops arriving. So the worst failure, the thing
died and stopped emitting, is the one that pages nobody.

`HealthyHostCount` uses `breaching`: if the target group stops reporting, the
likeliest explanation is that there are no hosts.

## Layout

```
bootstrap/            S3 state backend, KMS key, GitHub OIDC roles. Run once.
modules/
  vpc/                3 tiers × N AZs, NAT, flow logs, S3 gateway endpoint
  security/           every security group and tier-to-tier rule
  storage/            artifacts + ALB access log buckets
  alb/                load balancer, target group, listeners
  compute/            launch template, ASG, instance role
  database/           RDS PostgreSQL, Secrets Manager, parameter group
  observability/      log groups, metric filters, alarms, dashboard, SNS
  platform/           composition root
environments/
  dev/ staging/ prod/ backend + provider + one module call
```

## Environment differences

Every difference is a deliberate trade, and the code says which:

| | dev | staging | prod |
| --- | --- | --- | --- |
| AZs | 2 | 3 | 3 |
| NAT gateways | 1 | 1 | **3** (one per AZ) |
| HTTPS enforced | no | **yes** | **yes** |
| Instances | 1 (t3.micro) | 2 (t3.small) | 3–12 (m7i-flex.large) |
| RDS Multi-AZ | no | **yes** | **yes** |
| Backup retention | 1 day | 7 days | **30 days** |
| Deletion protection | no | **yes** | **yes** |
| Log retention | 7 days | 30 days | 90 days |
| Interface endpoints | no | no | **yes** |

**Staging matches production structurally, not in scale.** A staging
environment shaped like dev tests nothing useful — it will not surface the
rolling-deploy race, the cross-AZ assumption, or the connection-pool exhaustion
that production hits.

## Testing

104 assertions via native `terraform test` with `mock_provider`. No credentials,
no AWS calls, nothing created — the whole suite runs in CI on a fork's pull
request.

| Module | Tests | Representative assertion |
| --- | ---: | --- |
| vpc | 14 | database tier has no default route; NAT gateways are in public subnets |
| compute | 17 | IMDSv2 required; ASG uses ELB health checks, not EC2 |
| alb | 16 | `drop_invalid_header_fields` on; idle timeout below backend keep-alive |
| database | 14 | never publicly accessible; deletion protection + skipped snapshot rejected |
| observability | 14 | `HealthyHostCount` treats missing data as breaching |
| security | 12 | app tier reachable only from the ALB; database has no egress |
| storage | 11 | ALB log bucket never uses KMS (it breaks delivery silently) |
| platform | 6 | ASG lands in private subnets, never public |

The composition tests earn their place: they caught both `count` bugs above,
which every module-level test passed straight through.

## Documentation

| Document | Contents |
| --- | --- |
| [docs/architecture.md](docs/architecture.md) | Design decisions and their costs |
| [docs/deployment.md](docs/deployment.md) | Bootstrap, rollout, CI/CD, rollback |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Symptom-first runbook |
| [docs/cost.md](docs/cost.md) | What each environment costs and why |
| [bootstrap/README.md](bootstrap/README.md) | The state-backend chicken-and-egg |
| [SECURITY.md](SECURITY.md) | Threat model and IAM design |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to add a module |

## Requirements

- Terraform **>= 1.10** (native S3 locking, cross-variable validation)
- AWS provider ~> 6.0
- An AWS account, and `tflint` / `trivy` for the optional lint and scan targets

## Known limitations

- **Single region.** No cross-region replication or DR. Multi-region is a
  different architecture, not a variable.
- **No CDN or WAF.** The ALB is the edge. CloudFront and WAF belong in front of
  it and are deliberately out of scope here.
- **No DNS.** No Route 53 records; `alb_dns_name` and `alb_zone_id` are exported
  for you to point an alias at.
- **The apply role holds `PowerUserAccess`.** Scoped IAM plus an explicit deny on
  self-escalation, but not least privilege. See [SECURITY.md](SECURITY.md) for
  why that is a deliberate, documented choice rather than an oversight.
- **Never applied against a real account in this repository's history.** Every
  configuration validates and 104 tests pass offline, but `terraform apply` has
  not been run. Treat the first apply in your account as a first apply.

## License

MIT — see [LICENSE](LICENSE).
