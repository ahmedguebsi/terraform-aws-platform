output "state_bucket" {
  description = "Name of the S3 bucket holding Terraform state. Put this in each environment's backend.tf."
  value       = aws_s3_bucket.state.id
}

output "state_bucket_arn" {
  description = "ARN of the state bucket."
  value       = aws_s3_bucket.state.arn
}

output "state_kms_key_arn" {
  description = "ARN of the KMS key encrypting state."
  value       = aws_kms_key.state.arn
}

output "state_kms_key_alias" {
  description = "Alias of the state encryption key."
  value       = aws_kms_alias.state.name
}

output "aws_region" {
  description = "Region hosting the state bucket."
  value       = var.aws_region
}

output "github_plan_role_arn" {
  description = "Role ARN for CI plan jobs. Read-only, assumable from any branch."
  value       = try(aws_iam_role.github_plan[0].arn, null)
}

output "github_apply_role_arn" {
  description = "Role ARN for CI apply jobs. Restricted to the configured deploy branches."
  value       = try(aws_iam_role.github_apply[0].arn, null)
}

# Emitted so the next step is copy-pasteable rather than a doc lookup. The
# single most common bootstrap mistake is a backend block whose bucket, key or
# region does not match what was actually created.
output "backend_configuration" {
  description = "Ready-made backend block for an environment's backend.tf."
  value       = <<-EOT
    terraform {
      backend "s3" {
        bucket       = "${aws_s3_bucket.state.id}"
        key          = "<environment>/terraform.tfstate"
        region       = "${var.aws_region}"
        encrypt      = true
        kms_key_id   = "${aws_kms_key.state.arn}"
        use_lockfile = true
      }
    }
  EOT
}

output "github_actions_secrets" {
  description = "Values to set as GitHub Actions repository variables."
  value = var.enable_github_oidc ? {
    AWS_REGION         = var.aws_region
    AWS_PLAN_ROLE_ARN  = aws_iam_role.github_plan[0].arn
    AWS_APPLY_ROLE_ARN = aws_iam_role.github_apply[0].arn
    TF_STATE_BUCKET    = aws_s3_bucket.state.id
  } : null
}
