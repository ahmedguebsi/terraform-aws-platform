# Production environment.
#
# Every difference from dev is a deliberate trade of money for resilience or
# safety. The comments say which, because "why does prod cost 6x dev" is a
# question somebody will ask.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project
      Environment = "prod"
      ManagedBy   = "terraform"
      Repository  = "terraform-aws-platform"
      # Only production carries this. It is what a cost report and an incident
      # review filter on.
      CriticalityTier = "tier-1"
    }
  }
}

module "platform" {
  source = "../../modules/platform"

  project     = var.project
  environment = "prod"

  # --- network: resilient --------------------------------------------------
  vpc_cidr = var.vpc_cidr
  # Three AZs and one NAT gateway EACH. ~$99/month against dev's ~$33, and it
  # buys two things: an AZ failure removes a third of capacity rather than all
  # egress, and traffic stays in-AZ so there is no cross-AZ data transfer bill.
  availability_zone_count = 3
  single_nat_gateway      = false

  # Instances reach SSM and CloudWatch over private endpoints rather than
  # through NAT. ~$21/month per service, and it removes that traffic from NAT
  # per-GB processing entirely.
  enable_interface_endpoints = true

  # --- ingress: HTTPS only -------------------------------------------------
  ingress_cidrs   = var.ingress_cidrs
  certificate_arn = var.certificate_arn
  # A missing certificate fails the plan rather than silently deploying a
  # plaintext load balancer.
  enforce_https = true

  # --- compute: capacity for failure ---------------------------------------
  # min_size 3 across 3 AZs means losing one AZ leaves 2 instances serving,
  # not 1. Sizing for N and then losing one is how a partial outage becomes a
  # total one.
  instance_type    = var.instance_type
  min_size         = 3
  max_size         = 12
  desired_capacity = 3
  app_port         = var.app_port

  # --- database: highly available ------------------------------------------
  db_instance_class    = var.db_instance_class
  db_allocated_storage = 100
  # Synchronous standby. Roughly doubles instance cost; turns a failure from
  # hours of restore into ~60 seconds of automatic failover.
  db_multi_az = true
  # 30 days of point-in-time recovery. The window that matters is "how long
  # before someone notices a bad migration", which is usually longer than a week.
  db_backup_retention_period = 30

  # --- observability -------------------------------------------------------
  log_retention_days    = 90
  alarm_email_addresses = var.alarm_email_addresses

  # --- safety: protected ---------------------------------------------------
  # Load balancer and database refuse deletion; the database always takes a
  # final snapshot. `terraform destroy` fails here by design, and unblocking it
  # requires a reviewed commit.
  enable_deletion_protection = true
}
