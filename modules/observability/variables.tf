variable "name" {
  description = "Name prefix, typically '<project>-<environment>'."
  type        = string
}

variable "environment" {
  description = "Environment name."
  type        = string
}

variable "alarm_email_addresses" {
  description = <<-EOT
    Email addresses subscribed to the alarm topic.

    Email is a starting point, not a destination. Move to PagerDuty or Opsgenie
    before anything here is genuinely on-call: email has no escalation, no
    acknowledgement and no way to tell whether anyone read it.

    Note subscriptions require manual confirmation -- AWS sends a link and the
    subscription stays 'pending' until someone clicks it. An unconfirmed
    subscription silently receives nothing.
  EOT
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  description = <<-EOT
    Application log retention.

    CloudWatch Logs defaults to NEVER EXPIRE, which is the single most common
    source of surprise CloudWatch bills. Always set this.
  EOT
  type        = number
  default     = 30

  validation {
    condition = contains(
      [1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_days
    )
    error_message = "log_retention_days must be a value CloudWatch Logs accepts. Never-expire is deliberately not offered."
  }
}

# --- which alarm groups to create ------------------------------------------
#
# These are explicit booleans rather than being derived from whether the
# corresponding ARN is null, and that is load-bearing.
#
# Deriving `count = var.alb_arn_suffix != null ? 1 : 0` reads better, but the
# ARN suffix comes from another module's resource and is UNKNOWN AT PLAN TIME on
# a first apply. Terraform then refuses the whole plan with:
#
#   The "count" value depends on resource attributes that cannot be determined
#   until apply
#
# A caller always knows at plan time whether it is creating an ALB, so the
# decision belongs in a variable it can set as a literal. The preconditions in
# main.tf catch the mismatch of enabling a group without supplying its ARN.

variable "enable_alb_alarms" {
  description = "Create load balancer and target group alarms. Requires alb_arn_suffix and target_group_arn_suffix."
  type        = bool
  default     = false
}

variable "enable_compute_alarms" {
  description = "Create Auto Scaling group alarms. Requires autoscaling_group_name."
  type        = bool
  default     = false
}

variable "enable_database_alarms" {
  description = "Create RDS alarms. Requires db_instance_id."
  type        = bool
  default     = false
}

# --- targets to monitor ----------------------------------------------------
# Each of these validates that it is present when its alarm group is enabled.
# Cross-variable validation requires Terraform 1.9+, which this repository
# already mandates. Preferred over resource preconditions because validation
# runs BEFORE resources are evaluated -- an alarm built with a null dimension
# would otherwise be created and sit in INSUFFICIENT_DATA forever, which is
# worse than a failed plan because nothing looks broken.

variable "alb_arn_suffix" {
  description = "ALB ARN suffix ('app/<name>/<id>'), used as a CloudWatch metric dimension."
  type        = string
  default     = null

  validation {
    condition     = !var.enable_alb_alarms || var.alb_arn_suffix != null
    error_message = "enable_alb_alarms is true but alb_arn_suffix is null."
  }
}

variable "target_group_arn_suffix" {
  description = "Target group ARN suffix, used as a CloudWatch metric dimension."
  type        = string
  default     = null

  validation {
    condition     = !var.enable_alb_alarms || var.target_group_arn_suffix != null
    error_message = "enable_alb_alarms is true but target_group_arn_suffix is null."
  }
}

variable "autoscaling_group_name" {
  description = "Auto Scaling group to monitor."
  type        = string
  default     = null

  validation {
    condition     = !var.enable_compute_alarms || var.autoscaling_group_name != null
    error_message = "enable_compute_alarms is true but autoscaling_group_name is null."
  }
}

variable "db_instance_id" {
  description = "RDS instance identifier to monitor."
  type        = string
  default     = null

  validation {
    condition     = !var.enable_database_alarms || var.db_instance_id != null
    error_message = "enable_database_alarms is true but db_instance_id is null."
  }
}

# --- thresholds ------------------------------------------------------------
variable "alb_5xx_threshold" {
  description = <<-EOT
    ALB-generated 5xx count over the evaluation period that triggers an alarm.

    This counts errors the LOAD BALANCER produced -- no healthy target, timeout
    reaching a target -- not errors the application returned. They mean
    different things and need different responses, so they are separate alarms.
  EOT
  type        = number
  default     = 10
}

variable "target_5xx_threshold" {
  description = "Application-returned 5xx count that triggers an alarm."
  type        = number
  default     = 25
}

variable "target_response_time_threshold" {
  description = "p99 target response time, in seconds, that triggers an alarm."
  type        = number
  default     = 2
}

variable "cpu_threshold" {
  description = "Average CPU percent that triggers an alarm."
  type        = number
  default     = 85
}

variable "database_cpu_threshold" {
  description = "RDS CPU percent that triggers an alarm."
  type        = number
  default     = 80
}

variable "database_free_storage_threshold_bytes" {
  description = <<-EOT
    Free RDS storage, in bytes, below which an alarm fires.

    Default 5 GiB. A database that fills its volume stops accepting writes --
    a hard outage, not a degradation. Alarm early enough to act.
  EOT
  type        = number
  default     = 5368709120
}

variable "database_connection_threshold" {
  description = "Connection count that triggers an alarm. Size against the instance class's max_connections."
  type        = number
  default     = 80
}

variable "alarm_evaluation_periods" {
  description = <<-EOT
    Consecutive periods a threshold must be breached before alarming.

    Two periods of 5 minutes means roughly 10 minutes to fire. One period is
    fast but noisy -- a single scrape blip pages someone.
  EOT
  type        = number
  default     = 2
}

variable "alarm_period_seconds" {
  description = "Seconds per evaluation period."
  type        = number
  default     = 300
}

variable "create_dashboard" {
  description = "Create a CloudWatch dashboard summarising the platform."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
