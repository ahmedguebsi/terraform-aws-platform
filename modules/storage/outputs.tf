output "artifacts_bucket_name" {
  description = "Artifacts bucket name."
  value       = aws_s3_bucket.artifacts.id
}

output "artifacts_bucket_arn" {
  description = "Artifacts bucket ARN, for IAM policies."
  value       = aws_s3_bucket.artifacts.arn
}

output "artifacts_bucket_regional_domain_name" {
  description = "Regional domain name of the artifacts bucket."
  value       = aws_s3_bucket.artifacts.bucket_regional_domain_name
}

output "logs_bucket_name" {
  description = "Access log bucket name, consumed by the ALB module."
  value       = aws_s3_bucket.logs.id
}

output "logs_bucket_arn" {
  description = "Access log bucket ARN."
  value       = aws_s3_bucket.logs.arn
}

output "alb_log_prefix" {
  description = <<-EOT
    Prefix the ALB must write access logs under.

    Exported rather than hardcoded in two places: the bucket policy only grants
    PutObject under this prefix, so an ALB configured with a different one fails
    to deliver logs -- silently.
  EOT
  value       = "alb"
}
