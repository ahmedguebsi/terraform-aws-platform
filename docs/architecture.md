# Architecture

## The shape

Three subnet tiers across N availability zones, with a strict one-way flow:
internet → ALB → application → database. Each hop is enforced twice, once by
routing and once by security groups.

```mermaid
flowchart TB
    subgraph vpc["VPC 10.x.0.0/16"]
        subgraph pub["public /24 per AZ"]
            ALB["ALB<br/>:443 · :80→301"]
            NAT["NAT gateway"]
        end
        subgraph priv["private /20 per AZ"]
            ASG["Auto Scaling group<br/>IMDSv2 · SSM · no SSH"]
        end
        subgraph db["database /24 per AZ<br/>NO DEFAULT ROUTE"]
            RDS["RDS PostgreSQL<br/>Multi-AZ · encrypted"]
        end
    end

    IGW(("Internet<br/>Gateway")) --> ALB
    ALB -->|"app SG only"| ASG
    ASG -->|"database SG only"| RDS
    ASG --> NAT --> IGW
    ASG -.->|"S3 gateway endpoint<br/>free, bypasses NAT"| S3[("S3")]
```

## Decisions

### 1. The database tier has no route off the VPC

The private tier reaches the internet through NAT. The database tier reaches
**nothing** — its route table contains only the local VPC route.

This is the entire reason there are three tiers rather than two. A compromised
database instance cannot exfiltrate data or pull down a second-stage payload,
because there is no path for it to use. That is a structural guarantee, not a
policy one: a security group rule can be edited in the console by someone
debugging at 2am, and a missing route cannot be worked around at all.

Egress is *also* denied at the database security group. Security groups are
stateful, so responses to inbound queries still flow; what is blocked is
connections the database itself initiates. Two independent controls, either of
which would suffice.

### 2. Security groups reference groups, not CIDRs — and live in one module

Every tier-to-tier rule uses `referenced_security_group_id`:

```hcl
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = var.app_port
  ...
}
```

Instances are created and destroyed by an ASG, so a CIDR-based rule is either
too broad — the whole subnet, including anything else that lands there — or
stale within a day.

**All groups live in `modules/security`.** This is the part people push back on,
so the reasoning: security group rules describe *relationships between tiers*.
If the ALB module owned the ALB group and compute owned the app group, then "the
ALB may reach the app" needs a rule in one module referencing an id from the
other — and the reverse rule creates a module dependency cycle Terraform cannot
resolve. The usual workaround is passing ids around as variables and hoping the
graph stays acyclic. Keeping the whole tier-to-tier policy in one file also
means the network policy reads as a single reviewable artifact, which is how you
want to hand it to an auditor.

Rules are separate resources (`aws_vpc_security_group_ingress_rule`), never
inline `ingress` blocks. Inline blocks are authoritative for the whole group, so
any rule added out-of-band is silently reverted on the next apply — which sounds
desirable until an incident responder's emergency rule vanishes mid-incident.

### 3. `count` must be resolvable at plan time

The bug that cost the most time here, and the one most worth internalising.

```hcl
# Reads well. Correct in isolation. Broken in composition.
count = var.alb_arn_suffix != null ? 1 : 0
```

When `alb_arn_suffix` is a literal or `null`, this is fine. When it arrives from
a sibling module's resource, it is **unknown at plan time on a first apply**, and
Terraform refuses the entire plan:

```
The "count" value depends on resource attributes that cannot be determined
until apply
```

This does not show up in module-level tests, because those pass literals. It
shows up on the very first `terraform plan` of a new environment — the worst
possible moment. The composition tests in `modules/platform/tests` exist
precisely to catch it, and did.

The fix: the caller always knows at plan time whether it is creating the thing,
so the decision belongs in an explicit boolean it sets as a literal.

```hcl
enable_alb_alarms = true          # in the composition root
count             = var.enable_alb_alarms ? 1 : 0   # in the module
```

The pairing is then guarded by **cross-variable validation** (Terraform 1.9+),
not a resource `precondition`:

```hcl
variable "alb_arn_suffix" {
  default = null
  validation {
    condition     = !var.enable_alb_alarms || var.alb_arn_suffix != null
    error_message = "enable_alb_alarms is true but alb_arn_suffix is null."
  }
}
```

Validation runs *before* any resource is evaluated. A precondition loses the race
against a policy document interpolating `"${null}/*"`, and the operator sees a
confusing template error instead of the message you wrote.

### 4. Terraform 1.10+, and no DynamoDB lock table

The stated project baseline was 1.9. This narrows it deliberately.

Terraform 1.10 added native S3 state locking (`use_lockfile = true`), replacing
the DynamoDB table every earlier backend needed. That removes:

- a resource to create, tag, monitor and pay for,
- a second service that must be reachable for any apply to proceed,
- a failure mode where the lock table and the state bucket drift apart.

Shipping new infrastructure in 2026 with the deprecated DynamoDB pattern would be
a legitimate review comment. The 1.9 fallback is documented in
[troubleshooting.md](troubleshooting.md) for anyone genuinely pinned.

### 5. One composition root, three thin environments

`modules/platform` wires the seven building blocks. Environments are a backend
block, a provider, one module call, and a tfvars file.

The alternative is each environment calling the modules directly. That is more
explicit and I considered it seriously — the wiring is ~150 lines, and three
copies is ~450 lines that must be kept in sync by hand. The failure mode is
specific and common: someone adds a module or changes an argument in production
and forgets staging, so the environment you test in stops resembling the one you
ship to.

The cost is one extra hop when reading the code. That is real, and it is smaller
than the drift.

### 6. Alarms always choose `treat_missing_data` explicitly

CloudWatch defaults to `missing`, which puts an alarm into INSUFFICIENT_DATA —
*not* ALARM — when its metric stops arriving. The consequence is perverse: the
most severe failure, where the thing died and stopped emitting metrics
altogether, is the one that pages nobody.

Every alarm in `modules/observability` states its choice and why:

| Alarm | Setting | Reasoning |
| --- | --- | --- |
| `HealthyHostCount` | **breaching** | No metric almost certainly means no hosts |
| RDS CPU / storage | **breaching** | RDS emits continuously; silence means it is not reporting |
| ALB 5xx | notBreaching | AWS omits this metric at zero, so absence means no errors |
| Application errors | notBreaching | The metric filter emits an explicit 0 when healthy |

That last row matters: the log metric filter sets `default_value = 0`, which
makes the series continuous. Without it the metric is absent when healthy and
`treat_missing_data` has to compensate, which makes the alarm ambiguous.

Latency alarms use **p99**, never Average. A service can hold a perfectly healthy
average while a tenth of requests time out.

### 7. AWS defaults that are wrong, and are overridden

A theme worth naming, because these are where most real incidents originate:

| Setting | AWS default | Here | Consequence of the default |
| --- | --- | --- | --- |
| `http_tokens` (IMDS) | `optional` | **required** | Any SSRF reads IAM credentials — the 2019 Capital One breach |
| ASG `health_check_type` | `EC2` | **ELB** | A deadlocked app stays "healthy" forever |
| `drop_invalid_header_fields` | `false` | **true** | HTTP request smuggling |
| CloudWatch log retention | never expire | **bounded** | The most common surprise CloudWatch bill |
| Default security group | allow all | **all rules revoked** | Anything landing in it gets unrestricted access |
| `map_public_ip_on_launch` | varies | **false** | Instances internet-reachable by accident |
| S3 ACLs | enabled | **BucketOwnerEnforced** | One more path to a public object |

### 8. SSM Session Manager instead of SSH

No `key_name` on the launch template, and no bastion by default. Session Manager
gives audited shell access to instances in private subnets with:

- no inbound port open anywhere,
- no key material to distribute, rotate or leak,
- every session recorded in CloudTrail.

A bastion is a host somebody must patch, monitor and eventually explain to an
auditor. The `allow_bastion_access` flag exists, defaults to false, and refuses
`0.0.0.0/0` for SSH outright.

## Costs of these choices

Being honest about the trade-offs:

- **The composition root adds indirection.** Reading "what does prod deploy"
  means opening two files, not one.
- **Security groups in one module means that module changes often.** Every new
  tier-to-tier path touches it, so it is a merge-conflict hotspot on a large team.
- **Explicit `enable_*` booleans are more verbose** than deriving from null, and
  a caller can now set the flag without the ARN. The validation catches that, but
  it is two things to keep in sync rather than one.
- **`terraform test` with mocks does not prove it applies.** It proves the
  configuration is internally consistent and that the properties asserted hold.
  A mocked apply cannot catch an IAM policy AWS rejects, a quota, or a service
  that behaves differently from its schema.

## What is deliberately absent

- **Multi-region.** A different architecture, not a variable. Cross-region
  replication, global tables and DNS failover each change the design.
- **CloudFront and WAF.** They belong in front of the ALB; adding them here would
  conflate the edge with the application platform.
- **Route 53 records.** `alb_dns_name` and `alb_zone_id` are exported. DNS
  ownership is usually a different team and a different state file.
- **Least-privilege CI IAM.** The apply role holds `PowerUserAccess` plus scoped
  IAM with an explicit self-escalation deny. A hand-written least-privilege
  policy that nobody maintains drifts into being subtly wrong, and
  wrong-but-trusted is worse than broad-but-honest. See
  [SECURITY.md](../SECURITY.md).

## Where I would go next

1. **Replace the ASG with ECS or EKS.** The compute module is the most likely
   thing to be swapped; the VPC, security, storage and observability modules
   would be untouched, which is a decent test of whether the seams are in the
   right places.
2. **Aurora Serverless v2** instead of a fixed RDS instance class, for
   environments with spiky load.
3. **`terraform plan` against a real account in CI on a schedule**, for drift
   detection. The workflow already emits a warning on a non-empty scheduled plan.
4. **Policy-as-code with OPA or Sentinel**, so "production must have deletion
   protection" is enforced at plan time rather than by a variable default.
