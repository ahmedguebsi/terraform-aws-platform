# Examples

Using the modules outside this repository's own `environments/`.

## Minimal VPC

The smallest useful thing: a two-AZ VPC with one NAT gateway.

```hcl
module "vpc" {
  source = "github.com/example/terraform-aws-platform//modules/vpc?ref=v1.0.0"

  name                    = "myapp-dev"
  cidr_block              = "10.50.0.0/16"
  availability_zone_count = 2

  # ~$33/month instead of ~$66. An AZ failure removes egress for every private
  # subnet, which for a development environment means someone waits.
  single_nat_gateway = true

  tags = { Project = "myapp" }
}
```

Pin `?ref=` to a tag. A module sourced from `main` changes under you, and the
change arrives during whatever apply you happen to run next.

## The whole platform

```hcl
module "platform" {
  source = "github.com/example/terraform-aws-platform//modules/platform?ref=v1.0.0"

  project     = "myapp"
  environment = "prod"

  vpc_cidr                = "10.60.0.0/16"
  availability_zone_count = 3
  single_nat_gateway      = false

  certificate_arn = aws_acm_certificate.main.arn
  enforce_https   = true

  instance_type    = "m7i-flex.large"
  min_size         = 3
  max_size         = 12
  desired_capacity = 3

  db_instance_class          = "db.m7g.large"
  db_multi_az                = true
  db_backup_retention_period = 30

  enable_deletion_protection = true
  alarm_email_addresses      = ["aws-alerts@example.com"]
}
```

## Pointing DNS at it

Deliberately not in the modules — DNS is usually a different team and a
different state file.

```hcl
resource "aws_route53_record" "app" {
  zone_id = data.aws_route53_zone.main.zone_id
  name    = "app.example.com"
  type    = "A"

  alias {
    name                   = module.platform.alb_dns_name
    zone_id                = module.platform.alb_zone_id
    evaluate_target_health = true
  }
}
```

`alb_zone_id` is the **load balancer's** hosted zone, not your domain's. Using
the wrong one is a common and confusing failure.

## Reading the database credentials from an instance

The password is never passed through user data or an environment variable —
both end up in a process listing or an instance-metadata dump. The instance role
already has `secretsmanager:GetSecretValue` on exactly this secret.

```bash
aws secretsmanager get-secret-value \
  --secret-id "$(terraform output -raw database_secret_arn)" \
  --query SecretString --output text
```

```json
{
  "engine": "postgres",
  "host": "myapp-prod.abcdefghij.eu-west-1.rds.amazonaws.com",
  "port": 5432,
  "dbname": "appdb",
  "username": "dbadmin",
  "password": "..."
}
```

Stored in the shape the AWS SDKs and RDS rotation lambdas expect, so a consumer
reads one secret and connects rather than assembling a URL from separate config.

## Deploying an application

Replace the compute module's default bootstrap:

```hcl
module "platform" {
  # ...
  user_data = base64encode(templatefile("${path.module}/bootstrap.sh.tftpl", {
    artifacts_bucket = "myapp-prod-artifacts-123456789012"
    secret_arn       = "arn:aws:secretsmanager:..."
    app_port         = 8000
  }))
}
```

```bash
#!/bin/bash
# bootstrap.sh.tftpl
set -euo pipefail

aws s3 cp "s3://${artifacts_bucket}/app/latest.tar.gz" /tmp/app.tar.gz
tar -xzf /tmp/app.tar.gz -C /opt/app

# Fetch the credential at boot rather than baking it into the image or passing
# it as an environment variable that shows up in `ps`.
export DATABASE_URL="$(aws secretsmanager get-secret-value \
  --secret-id '${secret_arn}' --query SecretString --output text \
  | jq -r '"postgresql://\(.username):\(.password)@\(.host):\(.port)/\(.dbname)"')"

systemctl enable --now myapp
```

The instance role already grants read on the artifacts bucket and on that one
secret. Nothing further is needed.

## Health check path

The target group probes `/ready` by default, and that default is deliberate.

Point it at a **readiness** endpoint, never liveness. Liveness answers "is the
process alive"; readiness answers "should traffic come here". A liveness endpoint
returns 200 while the application is still loading configuration or warming a
cache, so the load balancer sends traffic to an instance that cannot serve it.

The inference service in this platform's sibling repository exposes both, for
exactly this reason.

```hcl
module "platform" {
  # ...
  health_check_path = "/ready"
}
```

## Overriding a module's defaults

Every default here is chosen for a small-to-medium production service. Where you
disagree, the variable exists — but read its description first, because several
encode a failure that is expensive to rediscover:

| Variable | Default | Why it is what it is |
| --- | --- | --- |
| `idle_timeout` (ALB) | 60 | Must be **below** the backend keep-alive, or clients see intermittent 502s with no server-side log |
| `health_check_grace_period` | 300 | Too short and the ASG kills instances that were still starting, which looks like a crash loop |
| `deregistration_delay` | 30 | The application's graceful shutdown must outlast this |
| `target_cpu_utilization` | 60 | Above ~70 you are saturated before scaling starts |
| `log_retention_days` | 30 | Never-expire is the most common surprise CloudWatch bill |
