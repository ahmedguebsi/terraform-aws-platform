# Contributing

## Setup

```bash
git clone https://github.com/example/terraform-aws-platform.git
cd terraform-aws-platform
make test      # 104 assertions, offline, no AWS credentials needed
```

Requires Terraform >= 1.10. `tflint` and `trivy` are optional but used by CI.

Set a shared plugin cache or every module downloads its own ~700MB copy of the
AWS provider — eleven times for a full run:

```bash
export TF_PLUGIN_CACHE_DIR="$HOME/.terraform.d/plugin-cache"
mkdir -p "$TF_PLUGIN_CACHE_DIR"
```

The Makefile and `scripts/test-all.sh` set it automatically.

## The gate

| Command | Enforces |
| --- | --- |
| `make fmt-check` | `terraform fmt` |
| `make validate` | Every module and environment |
| `make test` | The above plus 104 `terraform test` assertions |
| `make lint` | tflint, including unused declarations |
| `make security` | Trivy misconfiguration scan |

Everything runs offline. A pull request from a fork gets the full correctness
gate, because none of it needs credentials.

## Adding a module

### 1. Structure

```
modules/<name>/
  versions.tf     required_version and provider constraints
  variables.tf    typed, described, validated
  main.tf         resources
  outputs.tf      described
  tests/<name>.tftest.hcl
```

`versions.tf` is not optional. Without it, a provider major-version upgrade
happens silently on whichever machine runs `init` next.

### 2. Rules that are not stylistic

**`count` must be resolvable at plan time.**

```hcl
count = var.some_arn != null ? 1 : 0     # NO if some_arn comes from a module
count = var.enable_thing ? 1 : 0          # YES
```

An ARN from a sibling module is unknown until apply, and Terraform refuses the
entire plan. This has already broken this repository once — see
[docs/architecture.md](docs/architecture.md#3-count-must-be-resolvable-at-plan-time).
Pair the flag with cross-variable `validation`, not a resource `precondition`:
validation runs before resources, so the operator gets your message rather than
a null interpolated into a policy ARN.

**Every variable is typed, described and validated where it can be.** tflint
enforces the first two. Validation is where you encode the knowledge — that S3
refuses an IA transition before 30 days, that RDS rejects `/` in a password,
that CloudWatch accepts only specific retention values. Each of those is a failed
apply you prevented.

**Never `count`/`for_each` on something with no `create_before_destroy` when a
name is fixed.** Target groups and launch templates use `name_prefix` for exactly
this: a fixed name deadlocks replacement.

**Security group rules are separate resources, never inline blocks.** Inline
blocks are authoritative for the whole group and silently revert any rule added
out-of-band — including an incident responder's emergency rule.

### 3. Tests

Every module has `tests/<name>.tftest.hcl` using `mock_provider`. No credentials,
no AWS calls, nothing created.

```hcl
mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  # Under `command = apply`, mocks invent random strings for computed
  # attributes and consuming resources reject them. Supply well-formed values.
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-west-1:123456789012:mock" }
  }
}

run "descriptive_name_stating_the_property" {
  command = plan          # apply only when you need computed values

  assert {
    condition     = aws_thing.this.setting == "expected"
    error_message = "why this matters, not what the assertion does"
  }
}
```

**Test the properties whose failure is expensive**, not coverage for its own
sake. Good assertions in this repository:

- the database tier has no default route
- IMDSv2 is required
- the ASG uses ELB health checks, not EC2
- `HealthyHostCount` treats missing data as breaching
- the ALB log bucket never uses KMS

Each of those is an AWS default that is wrong, or a failure that is silent.

**Error messages explain the consequence.** `"health_check_type must be ELB so a
broken application is actually replaced"` is useful at 3am. `"expected ELB"` is
not.

**Use `expect_failures` for validation.** It proves the guard rail works, which
is the part that decays silently.

### 4. Composition

If the module is part of the platform, wire it into `modules/platform/main.tf`
and add a composition test. Module tests pass literals; composition tests catch
the wiring — which is where both real bugs in this repository lived.

## Adding an environment

Copy `environments/dev`, then change:

- `backend.tf` — the state `key`
- `variables.tf` — a **non-overlapping** `vpc_cidr` (CIDRs cannot be changed
  after creation, only extended)
- `main.tf` — the `environment` value and the settings that differ

Add it to `modules/platform/variables.tf`'s `environment` validation, or the plan
fails — which is the intent, since `environment` drives every safety default.

## Style

- `snake_case` for everything, enforced by tflint.
- Comments explain **why**, never what. `# create a bucket` is noise;
  `# SSE-S3 not KMS: the ALB log delivery service cannot write to a
  KMS-encrypted bucket, and it fails silently` is the reason someone does not
  "fix" it next year.
- Prefer a `validation` block over a comment saying "must be at least 30".
- Long explanations go in the module header, short ones inline.

## Commits and PRs

```
feat(vpc): add IPv6 support behind a feature flag
fix(compute): make artifacts policy count plan-time resolvable
docs(cost): explain why staging keeps Multi-AZ
```

State what changed, why, and how you verified it — not "tests pass", but what
you ran.

Before opening:

```bash
make fmt
make test
make lint
```

## Reviewing

Ask for:

- **Does any `count` depend on a module output?** The failure only appears on a
  first apply in a new environment.
- **Does a new `variable` have a description, type and validation?**
- **Do the tests assert a property, or restate the implementation?**
- **What does this cost?** Especially NAT gateways, interface endpoints and
  Multi-AZ.
- **What happens on destroy?** Does it need `prevent_destroy` or
  `deletion_protection`?
- **Is it a silent failure?** ALB log prefixes, KMS on log buckets, unconfirmed
  SNS subscriptions and INSUFFICIENT_DATA alarms all fail with no error at all.

## Security issues

Do not open a public issue. See [SECURITY.md](SECURITY.md).
