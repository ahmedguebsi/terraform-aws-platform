variable "project" {
  description = "Project slug."
  type        = string
  default     = "platform"
}

variable "environment" {
  description = "Environment name. Drives every safety default below."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging or prod."
  }
}

# --- network ---------------------------------------------------------------
variable "vpc_cidr" {
  description = "VPC CIDR. Must not overlap any VPC you might peer with."
  type        = string
  default     = "10.0.0.0/16"
}

variable "availability_zone_count" {
  description = "AZs to span."
  type        = number
  default     = 3
}

variable "single_nat_gateway" {
  description = "One NAT gateway instead of one per AZ. Saves ~$33/month per AZ, costs AZ-independent egress."
  type        = bool
  default     = false
}

variable "enable_interface_endpoints" {
  description = "Create SSM/logs interface endpoints (~$7/month each per AZ)."
  type        = bool
  default     = false
}

# --- ingress ---------------------------------------------------------------
variable "ingress_cidrs" {
  description = "Source CIDRs allowed to reach the load balancer."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "certificate_arn" {
  description = "ACM certificate for the HTTPS listener. Required when enforce_https is true."
  type        = string
  default     = null
}

variable "enforce_https" {
  description = "Fail the plan if no certificate is supplied. True for staging and production."
  type        = bool
  default     = false
}

# --- compute ---------------------------------------------------------------
variable "app_port" {
  description = "Port the application listens on."
  type        = number
  default     = 8000
}

variable "health_check_path" {
  description = "Readiness path the target group probes."
  type        = string
  default     = "/ready"
}

variable "instance_type" {
  description = "EC2 instance type."
  type        = string
  default     = "t3.small"
}

variable "min_size" {
  description = "Minimum instances."
  type        = number
  default     = 2
}

variable "max_size" {
  description = "Maximum instances."
  type        = number
  default     = 6
}

variable "desired_capacity" {
  description = "Starting instance count."
  type        = number
  default     = 2
}

variable "user_data" {
  description = "Base64-encoded user data. Null uses the compute module's default bootstrap."
  type        = string
  default     = null
}

# --- database --------------------------------------------------------------
variable "db_instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t4g.micro"
}

variable "db_allocated_storage" {
  description = "Initial RDS storage in GiB."
  type        = number
  default     = 20
}

variable "db_multi_az" {
  description = "Synchronous standby in a second AZ. Doubles cost, turns hours of recovery into ~60 seconds."
  type        = bool
  default     = false
}

variable "db_backup_retention_period" {
  description = "Days of automated backups and point-in-time recovery."
  type        = number
  default     = 7
}

variable "db_engine_version" {
  description = "PostgreSQL version."
  type        = string
  default     = "16.4"
}

# --- observability ---------------------------------------------------------
variable "alarm_email_addresses" {
  description = "Addresses subscribed to the alarm topic. Each requires manual confirmation."
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  description = "Application log retention."
  type        = number
  default     = 30
}

# --- safety ----------------------------------------------------------------
variable "enable_deletion_protection" {
  description = <<-EOT
    Protect the load balancer and database from deletion.

    Deliberately a single switch rather than one per resource: an environment is
    either disposable or it is not, and letting them diverge is how a production
    database ends up unprotected while the load balancer beside it is fine.
  EOT
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags merged onto everything."
  type        = map(string)
  default     = {}
}
