variable "name" {
  description = "Name prefix, typically '<project>-<environment>'."
  type        = string
}

variable "vpc_id" {
  description = "VPC hosting the instances."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets for the Auto Scaling group."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "Span at least two availability zones, or an AZ failure takes the whole service down."
  }
}

variable "security_group_ids" {
  description = "Security groups for the instances."
  type        = list(string)
}

variable "target_group_arns" {
  description = "Target groups the ASG registers instances with."
  type        = list(string)
  default     = []
}

variable "instance_type" {
  description = <<-EOT
    EC2 instance type.

    t3.small is a reasonable default for a small service: burstable, cheap, and
    2 GiB of memory is enough for a container plus the agents. Move to a
    non-burstable family (m7i, c7i) once sustained CPU exceeds the baseline,
    because a t-family instance that exhausts its credits throttles hard and the
    symptom looks like an application performance problem.
  EOT
  type        = string
  default     = "t3.small"
}

variable "min_size" {
  description = "Minimum instances."
  type        = number
  default     = 2

  validation {
    condition     = var.min_size >= 1
    error_message = "min_size must be at least 1."
  }
}

variable "max_size" {
  description = "Maximum instances. Set this above desired_capacity or scaling cannot happen."
  type        = number
  default     = 6
}

variable "desired_capacity" {
  description = "Starting instance count."
  type        = number
  default     = 2
}

variable "app_port" {
  description = "Port the application listens on."
  type        = number
  default     = 8000
}

variable "health_check_grace_period" {
  description = <<-EOT
    Seconds after launch before ASG health checks count.

    Must exceed the time from instance start to the application answering its
    readiness endpoint -- boot, container pull, model load, warmup. Too short
    and the ASG kills instances that were still starting, producing an infinite
    launch/terminate loop that looks like a crash but is a timing bug.
  EOT
  type        = number
  default     = 300
}

variable "target_cpu_utilization" {
  description = <<-EOT
    Target average CPU for the scaling policy.

    Target tracking adjusts capacity to hold this value. 60 leaves headroom for
    a traffic spike while a new instance boots -- targeting 80+ means you are
    already saturated by the time scaling starts, and the scale-out takes
    minutes.
  EOT
  type        = number
  default     = 60

  validation {
    condition     = var.target_cpu_utilization > 0 && var.target_cpu_utilization <= 90
    error_message = "target_cpu_utilization must be between 1 and 90; above 90 leaves no headroom to scale into."
  }
}

variable "enable_target_tracking" {
  description = "Create a CPU target-tracking scaling policy."
  type        = bool
  default     = true
}

variable "root_volume_size" {
  description = "Root EBS volume size in GiB."
  type        = number
  default     = 20
}

variable "root_volume_type" {
  description = <<-EOT
    Root EBS volume type.

    gp3 over gp2 always: it is cheaper per GiB, and baseline IOPS and throughput
    are provisioned independently of size rather than scaling with it.
  EOT
  type        = string
  default     = "gp3"

  validation {
    condition     = contains(["gp3", "gp2", "io2"], var.root_volume_type)
    error_message = "root_volume_type must be gp3, gp2 or io2."
  }
}

variable "enable_artifacts_access" {
  description = <<-EOT
    Grant the instance role read access to the artifacts bucket.

    An explicit boolean rather than deriving from `artifacts_bucket_arn != null`,
    and that is load-bearing: the ARN normally comes from another module's
    resource and is UNKNOWN AT PLAN TIME on a first apply. A `count` that
    depends on it makes Terraform refuse the entire plan with

      The "count" value depends on resource attributes that cannot be
      determined until apply

    The caller always knows at plan time whether it has a bucket, so the
    decision belongs in a variable it can set as a literal.
  EOT
  type        = bool
  default     = false
}

variable "artifacts_bucket_arn" {
  description = "Artifacts bucket the instance role may read. Required when enable_artifacts_access is true."
  type        = string
  default     = null

  # Cross-variable references in validation require Terraform 1.9+, which this
  # repository already mandates. Preferred over a resource precondition because
  # variable validation runs BEFORE any resource is evaluated -- a precondition
  # loses the race against the policy document interpolating a null ARN into
  # "null/*", and the operator sees a confusing template error instead of this
  # message.
  validation {
    condition     = !var.enable_artifacts_access || var.artifacts_bucket_arn != null
    error_message = "enable_artifacts_access is true but artifacts_bucket_arn is null."
  }
}

variable "log_group_name" {
  description = "CloudWatch log group the instances write to."
  type        = string
  default     = null
}

variable "kms_key_arn" {
  description = "KMS key for EBS encryption. Null uses the AWS-managed EBS key."
  type        = string
  default     = null
}

variable "user_data" {
  description = <<-EOT
    Base64-encoded user data. Null uses the module's default bootstrap script.

    The default installs and starts the SSM and CloudWatch agents and reports
    readiness; supply your own to deploy an actual application.
  EOT
  type        = string
  default     = null
}

variable "enable_detailed_monitoring" {
  description = <<-EOT
    Enable 1-minute CloudWatch metrics instead of the default 5-minute.

    Costs a few dollars per instance per month. Worth it anywhere you autoscale:
    at 5-minute granularity a traffic spike is three data points old before the
    scaling policy reacts.
  EOT
  type        = bool
  default     = true
}

variable "instance_refresh_min_healthy_percentage" {
  description = <<-EOT
    Percentage of capacity kept in service during a rolling instance refresh.

    90 means replace roughly one instance at a time on a 10-instance group. 100
    requires spare capacity above max_size and will stall if there is none.
  EOT
  type        = number
  default     = 90
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
