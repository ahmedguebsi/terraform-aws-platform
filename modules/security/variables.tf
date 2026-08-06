variable "name" {
  description = "Name prefix, typically '<project>-<environment>'."
  type        = string
}

variable "vpc_id" {
  description = "VPC these security groups belong to."
  type        = string
}

variable "vpc_cidr_block" {
  description = "VPC CIDR, used for rules that legitimately span the whole VPC."
  type        = string
}

variable "ingress_cidrs" {
  description = <<-EOT
    Source CIDRs allowed to reach the load balancer.

    Defaults to the whole internet because this fronts a public web tier. For an
    internal service, narrow this to your corporate ranges or a VPN CIDR --
    0.0.0.0/0 on an internal ALB is a finding, not a default.
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.ingress_cidrs) > 0
    error_message = "ingress_cidrs must not be empty; an ALB nothing can reach is not useful."
  }

  validation {
    condition     = alltrue([for c in var.ingress_cidrs : can(cidrhost(c, 0))])
    error_message = "every entry in ingress_cidrs must be a valid IPv4 CIDR."
  }
}

variable "enable_http_listener" {
  description = <<-EOT
    Allow port 80 on the load balancer.

    Kept on by default only so the ALB can redirect to HTTPS. The listener
    itself performs a 301; no application traffic is served over plaintext.
  EOT
  type        = bool
  default     = true
}

variable "app_port" {
  description = "Port the application listens on behind the load balancer."
  type        = number
  default     = 8000

  validation {
    condition     = var.app_port > 0 && var.app_port <= 65535
    error_message = "app_port must be a valid TCP port."
  }
}

variable "database_port" {
  description = "Database port. 5432 for PostgreSQL, 3306 for MySQL."
  type        = number
  default     = 5432
}

variable "allow_bastion_access" {
  description = <<-EOT
    Create a bastion security group and allow it to reach the app and database
    tiers.

    Off by default, and it should stay off. Session Manager gives shell access
    to private instances with no inbound port, no SSH key to manage and full
    CloudTrail auditing -- a bastion is a host you must patch, monitor and
    eventually explain to an auditor. Enable this only when SSM genuinely is not
    an option.
  EOT
  type        = bool
  default     = false
}

variable "bastion_ingress_cidrs" {
  description = "Source CIDRs allowed to SSH to the bastion, when one exists."
  type        = list(string)
  default     = []

  validation {
    condition     = !contains(var.bastion_ingress_cidrs, "0.0.0.0/0")
    error_message = "Refusing 0.0.0.0/0 for bastion SSH. Restrict to known office or VPN ranges."
  }
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
