# Troubleshooting

Symptom first. Each entry says how to confirm the cause before changing
anything.

## Plan and apply

### `The "count" value depends on resource attributes that cannot be determined until apply`

The most instructive failure in this repository, and one it has already been
fixed for once.

A module derived `count` from a value passed by a sibling module. On a first
apply that value does not exist yet, so Terraform cannot know how many instances
to plan and refuses the whole plan.

```hcl
count = var.some_arn != null ? 1 : 0   # breaks when some_arn comes from a module
```

Fix by making the decision an explicit boolean the caller sets as a literal:

```hcl
# module
count = var.enable_thing ? 1 : 0

# caller
enable_thing = true
thing_arn    = module.other.arn
```

Then pair them with cross-variable validation so enabling without the ARN fails
cleanly. See [architecture.md](architecture.md#3-count-must-be-resolvable-at-plan-time).

### `Error acquiring the state lock`

Another apply holds it, or a previous one died mid-run.

```bash
# The error prints the lock ID, who holds it and when it was taken.
# READ THAT before doing anything.
```

If the holder is a CI run still in progress, wait. If it died:

```bash
make unlock ENV=dev LOCK_ID=<id-from-the-error>
```

Force-unlocking a *live* apply lets two writers corrupt state. Confirm nothing is
running first — check the Actions tab and ask.

### `Backend configuration changed`

`backend.hcl` differs from what state was initialised with, or is missing.

```bash
make backend-config ENV=dev    # regenerate from the bootstrap outputs
make init ENV=dev
```

If you genuinely intend to move state, `terraform init -migrate-state`.

### `Error: Unsupported argument` after pulling changes

A module's variables changed. Re-init so the module cache updates:

```bash
cd environments/dev && terraform init -upgrade
```

### The plan wants to replace something you did not touch

Check the `# forces replacement` annotations in the plan output. Common causes:

| Symptom | Cause |
| --- | --- |
| Whole VPC replacing | `vpc_cidr` or `availability_zone_count` changed |
| RDS replacing | `identifier` changed — **this destroys the database** |
| ASG replacing | Subnet ids changed, usually from an AZ count change |
| Target group replacing | Normal — `name_prefix` + `create_before_destroy` handles it |

An RDS replacement is the dangerous one. Stop and check whether you meant it.

### `InvalidParameterException: publicly accessible DB instance must be in a subnet group with public subnets`

You set `publicly_accessible = true`. Do not. The database subnets have no
internet route, and this module hardcodes it to `false` for good reason.

## Runtime

### The ALB returns 503 with no healthy targets

```bash
aws elbv2 describe-target-health --target-group-arn <arn>
```

The `Reason` field is the whole answer:

| Reason | Meaning |
| --- | --- |
| `Target.FailedHealthChecks` | The app is up but the health check path returns non-200 |
| `Target.Timeout` | The app is not listening on `app_port`, or the SG blocks it |
| `Target.NotInUse` | The target is not registered — check the ASG attachment |
| `Elb.InitialHealthChecking` | Still starting; wait out `health_check_grace_period` |

Point the health check at a **readiness** endpoint, not liveness. Liveness
returns 200 while the app is still loading, so the ALB sends traffic to an
instance that cannot serve it.

### Instances launch and terminate in a loop

`health_check_grace_period` is shorter than the time from boot to the app
answering its readiness probe. The ASG kills instances that were still starting,
which looks exactly like a crash loop but is a timing bug.

```bash
aws autoscaling describe-scaling-activities --auto-scaling-group-name <name> --max-items 10
```

Raise the grace period to comfortably exceed boot + container pull + warmup.

### Instances cannot reach the internet

Check in this order — the failure is almost always one of these three:

```bash
# 1. Is the NAT gateway in a PUBLIC subnet? A NAT in a private subnet has no
#    route to the IGW and provides no egress at all, silently.
aws ec2 describe-nat-gateways --filter Name=vpc-id,Values=<vpc-id> \
  --query 'NatGateways[].[NatGatewayId,SubnetId,State]' --output table

# 2. Does the private route table have a 0.0.0.0/0 route to it?
aws ec2 describe-route-tables --filters Name=vpc-id,Values=<vpc-id> \
  --query 'RouteTables[].[RouteTableId,Routes]'

# 3. Does the app security group allow egress? It is scoped to 443 + DNS,
#    not allow-all -- plaintext HTTP and odd ports are deliberately blocked.
```

### Cannot connect to the database from an instance

The database SG only accepts traffic from the app SG, and only on the database
port. Verify the instance is actually in the app group:

```bash
aws ec2 describe-instances --instance-ids <id> \
  --query 'Reservations[].Instances[].SecurityGroups'
```

Also confirm TLS: `rds.force_ssl = 1` in the parameter group means plaintext
connections are refused by the database itself. A client with `sslmode=disable`
fails with an authentication-looking error that is actually a TLS error.

### `Session Manager` cannot connect to an instance

```bash
aws ssm describe-instance-information --query 'InstanceInformationList[].[InstanceId,PingStatus]'
```

The SSM agent needs to reach the SSM endpoints. Either the private subnet has NAT
egress on 443, or interface endpoints are enabled
(`enable_interface_endpoints = true`). If neither is true, the agent cannot
register and the instance never appears.

## Observability

### ALB access logs are empty

Three causes, all silent — nothing errors, the bucket is just empty.

1. **The prefix does not match the bucket policy.** The policy grants
   `PutObject` only under `alb/*`. The platform passes
   `module.storage.alb_log_prefix` for exactly this reason; a hardcoded value
   that drifts produces no logs and no error.
2. **The bucket is KMS-encrypted.** The ALB log delivery service cannot write to
   a bucket using a customer-managed key. This module forces `AES256` on the log
   bucket even when a KMS key is configured elsewhere.
3. **Wrong region's ELB service account.** Handled by
   `data.aws_elb_service_account`, which is why there is no hardcoded lookup
   table here.

```bash
aws s3 ls s3://<logs-bucket>/alb/ --recursive | head
```

### An alarm sits in INSUFFICIENT_DATA forever

Either the metric has never been emitted, or a dimension is wrong.

```bash
aws cloudwatch describe-alarms --alarm-names <name> \
  --query 'MetricAlarms[].[MetricName,Namespace,Dimensions,StateValue]'
```

ALB metrics are dimensioned by the **ARN suffix** (`app/name/id`), not the full
ARN. Passing the ARN produces an alarm that never matches anything.

Note this is why `enable_*_alarms` is validated against its ARN — enabling a
group without its dimension would create exactly this silent no-op.

### Alarm emails never arrive

The subscription is almost certainly unconfirmed. AWS sends a link; Terraform
cannot click it, and an unconfirmed subscription receives nothing.

```bash
aws sns list-subscriptions-by-topic --topic-arn <arn> \
  --query 'Subscriptions[].[Endpoint,SubscriptionArn]' --output table
```

`SubscriptionArn` of `PendingConfirmation` is the answer.

### CloudWatch bill is unexpectedly large

Log retention. CloudWatch Logs defaults to **never expire**, which is the single
most common cause.

```bash
aws logs describe-log-groups \
  --query 'logGroups[?!retentionInDays].[logGroupName]' --output table
```

Every group this repository creates sets retention explicitly. Groups created by
a service (Lambda, API Gateway) will not, and are usually the culprit.

## State

### State is corrupted or a resource was removed by mistake

The bucket is versioned specifically for this:

```bash
aws s3api list-object-versions --bucket <state-bucket> --prefix dev/terraform.tfstate \
  --query 'Versions[:5].[VersionId,LastModified]' --output table

aws s3api get-object --bucket <state-bucket> --key dev/terraform.tfstate \
  --version-id <id> restored.tfstate

# Inspect it before pushing. Pushing the wrong state is worse than the problem.
terraform state pull > current.tfstate
diff <(jq -S . current.tfstate) <(jq -S . restored.tfstate) | head -40
terraform state push restored.tfstate
```

### A resource exists in AWS but not in state

```bash
terraform import 'module.platform.module.vpc.aws_vpc.this' vpc-0123456789abcdef0
terraform plan   # must show no changes; if it does, the import was wrong
```

Terraform 1.5+ also supports `import` blocks, which are reviewable in a PR and
preferred for anything non-trivial.

### `terraform destroy` fails on the state bucket

Working as designed. `prevent_destroy` is on the bucket, and removing it requires
editing `bootstrap/main.tf` in a reviewed commit. Destroy every environment
first — a state bucket deleted while environments still exist orphans real
infrastructure with no record of it.

## Tooling

### `terraform init` is slow, or downloads the provider repeatedly

Each module directory keeps its own `.terraform`. Without a shared cache the
~700MB AWS provider is downloaded once per directory — eleven times for this
repository.

```bash
export TF_PLUGIN_CACHE_DIR="$HOME/.terraform.d/plugin-cache"
mkdir -p "$TF_PLUGIN_CACHE_DIR"
```

The Makefile and `scripts/test-all.sh` set this automatically.

### `terraform test` fails with `is an invalid ARN: arn: invalid prefix`

Under `command = apply`, `mock_provider` invents random strings for computed
attributes, and the consuming resource rejects them for not matching AWS's
format rules. Add a `mock_resource` block with a well-formed value:

```hcl
mock_resource "aws_sns_topic" {
  defaults = { arn = "arn:aws:sns:eu-west-1:123456789012:mock" }
}
```

### `terraform test` fails with `Unknown condition value`

The assertion depends on a value not known until apply — subnet ids, ARNs,
anything computed. Change that `run` block to `command = apply`. With
`mock_provider` an apply is still entirely offline and creates nothing.

### Pinned to Terraform 1.9 and `use_lockfile` is rejected

Native S3 locking needs 1.10+. The 1.9 fallback is a DynamoDB table:

```hcl
# bootstrap/main.tf
resource "aws_dynamodb_table" "locks" {
  name         = "${var.project}-tflocks"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }
}
```

```hcl
# environments/*/backend.tf -- replace use_lockfile
dynamodb_table = "platform-tflocks"
```

Upgrading to 1.10 and deleting the table is the better move.

## Getting help

Include:

```bash
terraform version
cd environments/<env> && terraform plan -no-color 2>&1 | tail -50
aws sts get-caller-identity
```

Review before sharing — a plan can contain account ids, ARNs and occasionally
resource attributes you would rather not publish.
