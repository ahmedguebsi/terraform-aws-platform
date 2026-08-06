variable "name" {
  description = "Name prefix, typically '<project>-<environment>'."
  type        = string
}

variable "environment" {
  description = "Environment name. Recorded in tags and in the final snapshot identifier."
  type        = string
}

variable "db_subnet_group_name" {
  description = "Subnet group from the VPC module. These subnets have no route off the VPC."
  type        = string
}

variable "security_group_ids" {
  description = "Security groups for the instance."
  type        = list(string)
}

variable "engine_version" {
  description = <<-EOT
    PostgreSQL major.minor version.

    Pin the major version; leaving it unpinned means a maintenance window can
    move you across a major release, which is never a silent operation.
  EOT
  type        = string
  default     = "16.4"
}

variable "instance_class" {
  description = <<-EOT
    RDS instance class.

    db.t4g.micro is Graviton-based: roughly 20% cheaper than the equivalent x86
    class for the same performance. Burstable, so watch CPU credit balance --
    a database that exhausts credits becomes dramatically slower in a way that
    looks like a query problem.
  EOT
  type        = string
  default     = "db.t4g.micro"
}

variable "allocated_storage" {
  description = "Initial storage in GiB."
  type        = number
  default     = 20

  validation {
    condition     = var.allocated_storage >= 20
    error_message = "RDS requires at least 20 GiB for gp3 storage."
  }
}

variable "max_allocated_storage" {
  description = <<-EOT
    Ceiling for storage autoscaling. Set equal to allocated_storage to disable.

    Autoscaling prevents the outage where a database fills its volume and stops
    accepting writes. The ceiling exists so a runaway process cannot silently
    grow the bill without bound.
  EOT
  type        = number
  default     = 100
}

variable "storage_type" {
  description = "EBS volume type. gp3 decouples IOPS from capacity."
  type        = string
  default     = "gp3"
}

variable "database_name" {
  description = "Name of the initial database."
  type        = string
  default     = "appdb"
}

variable "master_username" {
  description = <<-EOT
    Master username.

    Not 'postgres' or 'admin': those are the first two guesses in any
    credential-stuffing attempt, and a non-default name costs nothing.
  EOT
  type        = string
  default     = "dbadmin"

  validation {
    condition     = !contains(["postgres", "admin", "root", "master"], lower(var.master_username))
    error_message = "Avoid default usernames; they are the first guesses in any credential attack."
  }
}

variable "multi_az" {
  description = <<-EOT
    Deploy a synchronous standby in another AZ.

    Roughly doubles instance cost and is the difference between a ~60 second
    automatic failover and a restore-from-backup measured in hours. Production
    should always be true; dev rarely needs it.
  EOT
  type        = bool
  default     = false
}

variable "backup_retention_period" {
  description = <<-EOT
    Days of automated backups.

    Also the window for point-in-time recovery, which is what you actually want
    after a bad migration -- restoring to 09:58 rather than to last night. Zero
    disables backups entirely and should never be used outside a scratch
    environment.
  EOT
  type        = number
  default     = 7

  validation {
    condition     = var.backup_retention_period >= 1 && var.backup_retention_period <= 35
    error_message = "backup_retention_period must be 1-35 days. Zero disables point-in-time recovery entirely."
  }
}

variable "backup_window" {
  description = "Daily backup window, UTC. Pick a low-traffic period."
  type        = string
  default     = "03:00-04:00"
}

variable "maintenance_window" {
  description = "Weekly maintenance window, UTC. Must not overlap the backup window."
  type        = string
  default     = "sun:04:30-sun:05:30"
}

variable "deletion_protection" {
  description = <<-EOT
    Refuse deletion via API or Terraform.

    True in production. Converts an accidental `terraform destroy` from data
    loss into a failed apply.
  EOT
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = <<-EOT
    Skip the final snapshot when the instance is deleted.

    True only in dev. In any environment holding real data, a final snapshot is
    the last line of defence against a deletion nobody meant to run.
  EOT
  type        = bool
  default     = false
}

variable "performance_insights_enabled" {
  description = <<-EOT
    Enable Performance Insights.

    Free at 7-day retention and the fastest route from 'the database is slow' to
    'this query is slow'. Not supported on some very small instance classes.
  EOT
  type        = bool
  default     = true
}

variable "monitoring_interval" {
  description = <<-EOT
    Enhanced Monitoring interval in seconds. 0 disables it.

    Enhanced Monitoring reads from the OS rather than the hypervisor, so it sees
    per-process CPU and real memory pressure that standard CloudWatch metrics
    cannot.
  EOT
  type        = number
  default     = 60

  validation {
    condition     = contains([0, 1, 5, 10, 15, 30, 60], var.monitoring_interval)
    error_message = "monitoring_interval must be 0, 1, 5, 10, 15, 30 or 60."
  }
}

variable "kms_key_arn" {
  description = "KMS key for storage encryption. Null uses the AWS-managed RDS key."
  type        = string
  default     = null
}

variable "apply_immediately" {
  description = <<-EOT
    Apply modifications at once rather than in the next maintenance window.

    True in dev for fast iteration. False in production, where an immediate
    apply can trigger an unplanned restart in the middle of the working day.
  EOT
  type        = bool
  default     = false
}

variable "auto_minor_version_upgrade" {
  description = "Allow AWS to apply minor engine upgrades during maintenance."
  type        = bool
  default     = true
}

variable "enabled_cloudwatch_logs_exports" {
  description = <<-EOT
    Log types shipped to CloudWatch Logs.

    'postgresql' carries slow queries, errors and connection failures. Without
    it those logs live only on the instance and vanish with it.
  EOT
  type        = list(string)
  default     = ["postgresql", "upgrade"]
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
