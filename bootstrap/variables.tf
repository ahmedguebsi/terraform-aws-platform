variable "project" {
  description = "Project slug, used as a prefix for all resource names."
  type        = string
  default     = "platform"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 chars, lowercase alphanumeric or hyphen, starting with a letter."
  }
}

variable "aws_region" {
  description = "Region hosting the state bucket. Keep state close to the infrastructure it describes."
  type        = string
  default     = "eu-west-1"
}

variable "state_bucket_name" {
  description = <<-EOT
    Globally unique name for the state bucket. Leave null to derive one from
    project + account id, which avoids the name collisions that make a
    hardcoded bucket name fail for the second person who runs this.
  EOT
  type        = string
  default     = null
}

variable "noncurrent_version_retention_days" {
  description = <<-EOT
    How long superseded state versions are kept.

    This is your undo button. State versioning is the only thing standing
    between a bad `terraform state rm` and a manual rebuild of the state file,
    so retention should be generous -- the objects are kilobytes.
  EOT
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_retention_days >= 30
    error_message = "Retain at least 30 days of state history; shorter windows have burned real teams."
  }
}

variable "enable_github_oidc" {
  description = <<-EOT
    Create an IAM OIDC provider and role for GitHub Actions.

    This is what lets CI run `terraform plan`/`apply` with short-lived
    credentials instead of a long-lived access key stored as a repo secret.
  EOT
  type        = bool
  default     = true
}

variable "github_repository" {
  description = "GitHub repo allowed to assume the CI role, as 'owner/name'."
  type        = string
  default     = "example/terraform-aws-platform"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be in 'owner/name' form."
  }
}

variable "github_deploy_branches" {
  description = <<-EOT
    Branches whose workflow runs may assume the APPLY role.

    Deliberately narrow. The trust policy is the only thing preventing any
    workflow in the repository -- including one added by a pull request from a
    fork -- from mutating production.
  EOT
  type        = list(string)
  default     = ["main"]
}

variable "tags" {
  description = "Tags applied to every resource created here."
  type        = map(string)
  default     = {}
}
