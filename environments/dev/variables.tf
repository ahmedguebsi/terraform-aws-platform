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
  description = <<-EOT
    VPC CIDR.

    Distinct per environment so the VPCs can be peered later without
    renumbering. A CIDR cannot be changed after creation -- only extended with a
    secondary block -- so overlapping ranges are a mistake you live with.
  EOT
  type        = string
  default     = "10.10.0.0/16"
}

variable "ingress_cidrs" {
  description = <<-EOT
    Source CIDRs allowed to reach the load balancer.

    Defaults to the internet for convenience. Narrow this to your office or VPN
    range: a development environment usually has weaker application-level
    controls, which makes it the softer target of the two.
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "app_port" {
  description = "Port the application listens on."
  type        = number
  default     = 8000
}

variable "alarm_email_addresses" {
  description = "Addresses subscribed to alarms. Each needs manual confirmation."
  type        = list(string)
  default     = []
}
