variable "name" {
  description = "Name prefix, typically '<project>-<environment>'."
  type        = string
}

variable "environment" {
  description = "Environment name. Drives the deletion-protection defaults below."
  type        = string
}

variable "force_destroy" {
  description = <<-EOT
    Allow `terraform destroy` to delete buckets that still contain objects.

    Convenient in dev, catastrophic in production -- it is the difference
    between a failed destroy and a silently emptied artifact bucket. The
    environment configurations set this true only for dev.
  EOT
  type        = bool
  default     = false
}

variable "enable_versioning" {
  description = <<-EOT
    Version objects in the artifacts bucket.

    Versioning is the only protection against an overwrite or a delete. It also
    means deletes become delete markers, so a `force_destroy` teardown has to
    remove versions too.
  EOT
  type        = bool
  default     = true
}

variable "artifact_retention_days" {
  description = "Days before noncurrent artifact versions are expired."
  type        = number
  default     = 90
}

variable "log_retention_days" {
  description = <<-EOT
    Days before ALB access logs are deleted.

    Access logs are usually the only record of who called what. Keep them at
    least as long as your incident-investigation window, and check whether a
    compliance regime dictates a floor.
  EOT
  type        = number
  default     = 90

  validation {
    condition     = var.log_retention_days >= 30
    error_message = "Keep at least 30 days of access logs; shorter windows leave incidents uninvestigable."
  }
}

variable "log_transition_days" {
  description = <<-EOT
    Days before access logs move to infrequent-access storage.

    Logs are written once and read rarely, which is exactly the access pattern
    S3 Infrequent Access is priced for. 30 days is the minimum S3 permits.
  EOT
  type        = number
  default     = 30

  validation {
    condition     = var.log_transition_days >= 30
    error_message = "S3 does not permit transitioning to STANDARD_IA before 30 days."
  }
}

variable "kms_key_arn" {
  description = <<-EOT
    Customer-managed KMS key for the artifacts bucket. Null uses SSE-S3.

    Note the ALB access log bucket is NOT KMS-encrypted regardless: the ALB log
    delivery service only supports SSE-S3 (AES256), and configuring KMS there
    causes log delivery to fail silently.
  EOT
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
