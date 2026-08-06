# Staging environment.
#
# Staging exists to catch what dev cannot: anything that only appears under a
# production-SHAPED topology. So it matches production structurally -- three
# AZs, HTTPS enforced, Multi-AZ database, deletion protection -- and differs
# only in scale.
#
# A staging environment that looks like dev tests nothing useful. If staging
# runs one AZ and one instance, it will not surface the cross-AZ assumption, the
# rolling-deploy race, or the connection-pool exhaustion that production hits.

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
      Environment = "staging"
      ManagedBy   = "terraform"
      Repository  = "terraform-aws-platform"
    }
  }
}

module "platform" {
  source = "../../modules/platform"

  project     = var.project
  environment = "staging"

  # --- network: production topology ----------------------------------------
  vpc_cidr                = var.vpc_cidr
  availability_zone_count = 3
  # The one structural concession: a single NAT gateway saves ~$66/month and the
  # thing it stops you testing (AZ-independent egress) is rarely what breaks.
  single_nat_gateway         = true
  enable_interface_endpoints = false

  # --- ingress: HTTPS enforced, same as production -------------------------
  # Certificate handling, redirect behaviour and mixed-content bugs must be
  # exercised here or they surface for the first time in production.
  ingress_cidrs   = var.ingress_cidrs
  certificate_arn = var.certificate_arn
  enforce_https   = true

  # --- compute: smaller, but still multi-instance --------------------------
  # Two instances, not one. A single instance cannot expose a rolling deploy
  # race, a sticky-session assumption, or a cache that was accidentally local.
  instance_type    = "t3.small"
  min_size         = 2
  max_size         = 4
  desired_capacity = 2
  app_port         = var.app_port

  # --- database: Multi-AZ, as in production --------------------------------
  # Kept on despite the cost: failover behaviour, the endpoint DNS change and
  # connection-pool recovery are exactly the things you want to have already
  # seen before production fails over at 3am.
  db_instance_class          = "db.t4g.small"
  db_allocated_storage       = 20
  db_multi_az                = true
  db_backup_retention_period = 7

  # --- observability -------------------------------------------------------
  log_retention_days    = 30
  alarm_email_addresses = var.alarm_email_addresses

  # --- safety: protected ---------------------------------------------------
  # Staging usually holds a copy of production data, which makes it a real
  # target and a real loss if destroyed.
  enable_deletion_protection = true
}
