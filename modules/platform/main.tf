# Composition root: wires the seven building-block modules into one platform.
#
# ## Why this exists rather than three copies of the same wiring
#
# Each environment could call the modules directly. That is more explicit, and
# it is what a lot of repositories do. But the wiring is ~150 lines and it is
# identical across dev, staging and production, so three copies is ~450 lines of
# near-duplicate code that must be kept in sync by hand. The failure mode is
# specific and common: someone adds a module or changes an argument in
# production and forgets staging, so the environment you test in stops
# resembling the one you ship to.
#
# The cost of this indirection is one extra hop when reading the code. That is a
# real cost, and it is smaller than the drift.
#
# Environments stay thin: a backend block, a provider, one module call, and a
# tfvars file expressing how that environment differs.

locals {
  name = "${var.project}-${var.environment}"

  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    },
    var.tags,
  )
}

module "vpc" {
  source = "../vpc"

  name                    = local.name
  cidr_block              = var.vpc_cidr
  availability_zone_count = var.availability_zone_count
  single_nat_gateway      = var.single_nat_gateway

  enable_flow_logs           = true
  enable_s3_gateway_endpoint = true
  enable_interface_endpoints = var.enable_interface_endpoints

  tags = local.common_tags
}

module "security" {
  source = "../security"

  name           = local.name
  vpc_id         = module.vpc.vpc_id
  vpc_cidr_block = module.vpc.vpc_cidr_block

  ingress_cidrs = var.ingress_cidrs
  app_port      = var.app_port
  database_port = 5432

  tags = local.common_tags
}

module "storage" {
  source = "../storage"

  name        = local.name
  environment = var.environment

  # Only a disposable environment may have its buckets emptied by a destroy.
  force_destroy     = var.environment == "dev"
  enable_versioning = true

  tags = local.common_tags
}

module "alb" {
  source = "../alb"

  name               = local.name
  vpc_id             = module.vpc.vpc_id
  subnet_ids         = module.vpc.public_subnet_ids
  security_group_ids = [module.security.alb_security_group_id]

  app_port          = var.app_port
  certificate_arn   = var.certificate_arn
  enforce_https     = var.enforce_https
  health_check_path = var.health_check_path

  access_logs_bucket = module.storage.logs_bucket_name
  # Taken from the storage module rather than hardcoded: the log bucket policy
  # only grants PutObject under this prefix, and a mismatch makes log delivery
  # fail silently.
  access_logs_prefix = module.storage.alb_log_prefix

  enable_deletion_protection = var.enable_deletion_protection

  tags = local.common_tags
}

module "observability" {
  source = "../observability"

  name        = local.name
  environment = var.environment

  alarm_email_addresses = var.alarm_email_addresses
  log_retention_days    = var.log_retention_days

  # Literals, not `x != null` checks. This module always creates all three, and
  # the observability module's `count` needs a value known at plan time -- an
  # ARN from a sibling module is not one on a first apply.
  enable_alb_alarms      = true
  enable_compute_alarms  = true
  enable_database_alarms = true

  alb_arn_suffix          = module.alb.alb_arn_suffix
  target_group_arn_suffix = module.alb.target_group_arn_suffix
  autoscaling_group_name  = module.compute.autoscaling_group_name
  db_instance_id          = module.database.db_instance_id

  tags = local.common_tags
}

module "compute" {
  source = "../compute"

  name               = local.name
  vpc_id             = module.vpc.vpc_id
  subnet_ids         = module.vpc.private_subnet_ids
  security_group_ids = [module.security.app_security_group_id]
  target_group_arns  = [module.alb.target_group_arn]

  instance_type    = var.instance_type
  min_size         = var.min_size
  max_size         = var.max_size
  desired_capacity = var.desired_capacity
  app_port         = var.app_port
  user_data        = var.user_data

  # Literal, for the same plan-time reason as the observability flags above.
  enable_artifacts_access = true
  artifacts_bucket_arn    = module.storage.artifacts_bucket_arn

  tags = local.common_tags
}

module "database" {
  source = "../database"

  name        = local.name
  environment = var.environment

  db_subnet_group_name = module.vpc.db_subnet_group_name
  security_group_ids   = [module.security.database_security_group_id]

  engine_version          = var.db_engine_version
  instance_class          = var.db_instance_class
  allocated_storage       = var.db_allocated_storage
  multi_az                = var.db_multi_az
  backup_retention_period = var.db_backup_retention_period

  deletion_protection = var.enable_deletion_protection
  # Inverse of deletion protection: a protected environment always takes a final
  # snapshot, a disposable one never bothers. The database module has a
  # precondition rejecting the contradictory combination.
  skip_final_snapshot = !var.enable_deletion_protection
  # Immediate applies can restart the database mid-day; only acceptable where
  # nothing depends on it.
  apply_immediately = var.environment == "dev"

  tags = local.common_tags
}

# Let the instances write to the application log group. Done here rather than in
# the compute module because compute must not depend on observability -- the
# alarms need the ASG name, so the dependency already runs the other way, and
# adding this edge inside compute would make it a cycle.
data "aws_iam_policy_document" "instance_logs" {
  statement {
    sid    = "WriteApplicationLogs"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["${module.observability.log_group_arn}:*"]
  }
}

resource "aws_iam_role_policy" "instance_logs" {
  name   = "write-application-logs"
  role   = module.compute.instance_role_name
  policy = data.aws_iam_policy_document.instance_logs.json
}

# Let the instances read the database credentials from Secrets Manager, rather
# than receiving a password through user data or an environment variable that
# ends up in a process listing.
data "aws_iam_policy_document" "instance_secrets" {
  statement {
    sid       = "ReadDatabaseCredentials"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [module.database.secret_arn]
  }
}

resource "aws_iam_role_policy" "instance_secrets" {
  name   = "read-database-credentials"
  role   = module.compute.instance_role_name
  policy = data.aws_iam_policy_document.instance_secrets.json
}
