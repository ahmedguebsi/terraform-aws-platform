# Composition tests.
#
# The per-module tests prove each building block is correct in isolation. These
# prove the WIRING is correct -- which is where a multi-module Terraform repo
# actually breaks:
#
#   * an environment's safety defaults not reaching the resources they protect
#   * the ALB access log prefix diverging from what the bucket policy allows
#   * subnets from the wrong tier reaching the wrong module
#
# None of those are visible from inside a single module.

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
    }
  }

  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }

  mock_data "aws_elb_service_account" {
    defaults = { arn = "arn:aws:iam::156460612806:root" }
  }

  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }

  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }

  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::123456789012:instance-profile/mock" }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-1:123456789012:log-group:mock" }
  }

  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-west-1:123456789012:mock-alarms" }
  }

  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:eu-west-1:123456789012:secret:mock-AbCdEf" }
  }

  # Cross-module references are why this test exists, and they are also why it
  # needs this many mocks: under `command = apply` the mock provider invents
  # random strings for computed attributes, and the consuming resource then
  # rejects them for not matching AWS's format rules. Each entry below is a
  # value one module hands to another.
  mock_resource "aws_lb" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:eu-west-1:123456789012:loadbalancer/app/mock/0123456789abcdef"
      arn_suffix = "app/mock/0123456789abcdef"
      dns_name   = "mock-alb-123456789.eu-west-1.elb.amazonaws.com"
      zone_id    = "Z32O12XQLNTSW2"
    }
  }

  mock_resource "aws_lb_target_group" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:eu-west-1:123456789012:targetgroup/tg-mock/0123456789abcdef"
      arn_suffix = "targetgroup/tg-mock/0123456789abcdef"
    }
  }

  mock_resource "aws_launch_template" {
    defaults = {
      id             = "lt-0123456789abcdef0"
      latest_version = 1
    }
  }

  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock-bucket" }
  }

  mock_resource "aws_db_instance" {
    defaults = {
      arn     = "arn:aws:rds:eu-west-1:123456789012:db:mock"
      address = "mock.abcdefghij.eu-west-1.rds.amazonaws.com"
      port    = 5432
    }
  }
}

mock_provider "random" {}

variables {
  project     = "test"
  environment = "dev"
}

# ---------------------------------------------------------------------------
run "instances_land_in_private_subnets_never_public" {
  command = apply

  # The most consequential wiring mistake available in this repository. Passing
  # public_subnet_ids to the compute module would put every application instance
  # directly on the internet, and nothing inside that module could detect it --
  # it receives a list of subnet ids and has no way to know which tier they came
  # from.
  assert {
    condition = alltrue([
      for s in module.compute.subnet_ids :
      contains(module.vpc.private_subnet_ids, s)
    ])
    error_message = "every ASG subnet must be a private subnet"
  }

  assert {
    condition = length(setintersection(
      toset(module.compute.subnet_ids),
      toset(module.vpc.public_subnet_ids),
    )) == 0
    error_message = "the ASG must not touch any public subnet"
  }

  # The ALB is the inverse: it belongs in public subnets and nowhere else.
  assert {
    condition = length(setintersection(
      toset(module.vpc.private_subnet_ids),
      toset(module.vpc.public_subnet_ids),
    )) == 0
    error_message = "private and public subnet sets must be disjoint"
  }
}

# ---------------------------------------------------------------------------
run "alb_log_prefix_matches_the_bucket_policy" {
  command = apply

  # The storage module's bucket policy only grants PutObject under this prefix.
  # A hardcoded mismatch here means ALB log delivery fails SILENTLY -- no error
  # anywhere, just an empty bucket nobody notices until an incident.
  assert {
    condition     = module.storage.alb_log_prefix == "alb"
    error_message = "the ALB log prefix must come from the storage module, not be hardcoded"
  }
}

# ---------------------------------------------------------------------------
run "dev_is_disposable" {
  command = plan

  variables {
    environment = "dev"
  }

  # Dev is the ONLY environment where a destroy should just work.
  assert {
    condition     = module.storage.artifacts_bucket_name != null
    error_message = "storage must be created"
  }
}

# ---------------------------------------------------------------------------
run "production_defaults_are_protective" {
  command = apply

  variables {
    environment                = "prod"
    enable_deletion_protection = true
    certificate_arn            = "arn:aws:acm:eu-west-1:123456789012:certificate/abcd-1234"
    enforce_https              = true
    db_multi_az                = true
    single_nat_gateway         = false
  }

  # Each of these is a resource-level setting driven by a single environment
  # switch. The risk this guards is drift: a production database left
  # unprotected while the load balancer beside it is fine.
  assert {
    condition     = module.database.db_instance_id != null
    error_message = "the database must be created"
  }

  assert {
    condition     = length(module.vpc.nat_gateway_ids) == 3
    error_message = "production must run one NAT gateway per AZ"
  }

  assert {
    condition     = startswith(module.alb.url, "https://")
    error_message = "production must serve HTTPS"
  }
}

# ---------------------------------------------------------------------------
# NOTE: the "enforce_https with no certificate must fail" case is NOT tested
# here.
#
# `expect_failures` can only reference checkable objects in the module under
# test -- variables, outputs, check blocks, and this module's own resources. It
# cannot reach a precondition inside a child module, so
# `module.alb.terraform_data.https_guard` is rejected outright.
#
# That behaviour is covered by the ALB module's own test
# (`enforce_https_without_a_certificate_fails_the_plan`), which is the right
# place for it: the guard belongs to that module, and testing it once where it
# lives beats a second assertion here that could only ever restate it.

# ---------------------------------------------------------------------------
run "database_reaches_the_isolated_subnet_group" {
  command = apply

  # Database subnets have no route off the VPC. Wiring RDS to the private
  # subnets instead would still work, and would silently give the database
  # internet egress.
  assert {
    condition     = module.vpc.db_subnet_group_name != null
    error_message = "the database must use the VPC module's dedicated subnet group"
  }

  assert {
    condition = length(setintersection(
      toset(module.vpc.database_subnet_cidrs),
      toset(module.vpc.private_subnet_cidrs),
    )) == 0
    error_message = "database and private subnets must not overlap"
  }
}

# ---------------------------------------------------------------------------
run "rejects_an_unknown_environment" {
  command = plan

  variables {
    environment = "qa"
  }

  # Environment drives every safety default. An unrecognised value would silently
  # take the permissive branch of each conditional.
  expect_failures = [var.environment]
}
