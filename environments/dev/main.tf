# Development environment.
#
# Optimised for cost and iteration speed, NOT resilience. Every difference from
# production is deliberate and listed in terraform.tfvars.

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

  # Applied to every resource that supports tagging, including ones created
  # implicitly by a module. Far more reliable than remembering to merge tags in
  # each module, and it is what makes cost allocation actually work.
  default_tags {
    tags = {
      Project     = var.project
      Environment = "dev"
      ManagedBy   = "terraform"
      Repository  = "terraform-aws-platform"
    }
  }
}

module "platform" {
  source = "../../modules/platform"

  project     = var.project
  environment = "dev"

  # --- network: cheap ------------------------------------------------------
  vpc_cidr = var.vpc_cidr
  # Two AZs, one NAT gateway. Saves ~$66/month over the production shape and
  # accepts that an AZ failure removes egress entirely -- which in dev means
  # someone waits, not that customers are affected.
  availability_zone_count = 2
  single_nat_gateway      = true

  # --- ingress -------------------------------------------------------------
  ingress_cidrs = var.ingress_cidrs
  # No certificate: plaintext HTTP is acceptable here and nowhere else.
  certificate_arn = null
  enforce_https   = false

  # --- compute: small ------------------------------------------------------
  instance_type    = "t3.micro"
  min_size         = 1
  max_size         = 2
  desired_capacity = 1
  app_port         = var.app_port

  # --- database: minimal ---------------------------------------------------
  db_instance_class          = "db.t4g.micro"
  db_allocated_storage       = 20
  db_multi_az                = false
  db_backup_retention_period = 1

  # --- observability: short retention --------------------------------------
  log_retention_days    = 7
  alarm_email_addresses = var.alarm_email_addresses

  # --- safety: disposable --------------------------------------------------
  # The only environment where this is false. Buckets may be emptied, the
  # database may be dropped without a final snapshot, and `terraform destroy`
  # works without a manual edit. That is the entire point of a dev environment.
  enable_deletion_protection = false
}
