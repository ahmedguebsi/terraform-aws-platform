# Terraform >= 1.10 is required across this repository.
#
# The stated project default was 1.9+, and this narrows it deliberately.
# Terraform 1.10 added native S3 state locking (`use_lockfile`), which replaces
# the DynamoDB lock table that every pre-1.10 backend needed. That removes:
#
#   * an entire AWS resource to create, tag, monitor and pay for,
#   * a second service that must be reachable for any apply to proceed,
#   * a failure mode where the lock table and the state bucket drift apart.
#
# Shipping new infrastructure in 2026 with the deprecated DynamoDB pattern would
# be a legitimate review comment. See docs/architecture.md for the full note.
#
# If you are pinned to 1.9, see docs/troubleshooting.md for the DynamoDB
# fallback -- it is a supported configuration, just not the default here.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # NOTE: no `backend` block. This is the chicken-and-egg module: it creates the
  # bucket that every other configuration uses as its backend, so it cannot
  # itself live in that bucket on the first apply. State is local.
  # See README.md in this directory for how to handle that state.
}
