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
  default     = "10.30.0.0/16"
}

variable "ingress_cidrs" {
  description = "Source CIDRs allowed to reach the load balancer."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "certificate_arn" {
  description = <<-EOT
    ACM certificate for the HTTPS listener.

    REQUIRED. enforce_https is true in this environment, so a null value fails
    the plan rather than deploying a plaintext load balancer.
  EOT
  type        = string
  default     = null
}

variable "instance_type" {
  description = <<-EOT
    EC2 instance type.

    Non-burstable by default. A t-family instance that exhausts its CPU credits
    throttles hard, and the symptom looks exactly like an application
    performance regression -- which sends people debugging the wrong thing.
  EOT
  type        = string
  default     = "m7i-flex.large"
}

variable "db_instance_class" {
  description = "RDS instance class. Graviton is ~20% cheaper for equivalent performance."
  type        = string
  default     = "db.m7g.large"
}

variable "app_port" {
  description = "Port the application listens on."
  type        = number
  default     = 8000
}

variable "alarm_email_addresses" {
  description = <<-EOT
    Addresses subscribed to alarms.

    For production this should be a PagerDuty or Opsgenie integration address,
    not a person. Email has no escalation and no acknowledgement.
  EOT
  type        = list(string)
  default     = []
}
