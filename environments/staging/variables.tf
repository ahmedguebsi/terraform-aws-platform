variable "aws_region" {
  description = "Region for this environment."
  type        = string
  default     = "eu-west-1"
}

variable "project" {
  description = "Project slug. Must match the value used in bootstrap."
  type        = string
  default     = "platform"
}

variable "vpc_cidr" {
  description = "VPC CIDR. Distinct from every other environment so they can be peered."
  type        = string
  default     = "10.20.0.0/16"
}

variable "ingress_cidrs" {
  description = <<-EOT
    Source CIDRs allowed to reach the load balancer.

    Narrow this. Staging typically holds production-like data behind
    production-like credentials with less scrutiny, which makes an
    internet-facing staging environment an attractive way into production.
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "certificate_arn" {
  description = "ACM certificate. REQUIRED: enforce_https is true here."
  type        = string
  default     = null
}

variable "app_port" {
  description = "Port the application listens on."
  type        = number
  default     = 8000
}

variable "alarm_email_addresses" {
  description = "Addresses subscribed to alarms."
  type        = list(string)
  default     = []
}
