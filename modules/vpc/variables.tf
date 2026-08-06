variable "name" {
  description = "Name prefix for all resources, typically '<project>-<environment>'."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,32}$", var.name))
    error_message = "name must be 2-33 chars, lowercase alphanumeric or hyphen, starting with a letter."
  }
}

variable "cidr_block" {
  description = <<-EOT
    VPC CIDR. A /16 is the usual choice: it leaves room to grow and costs
    nothing, since private IP space is free.

    Pick a range that does not overlap any other VPC you might ever peer with,
    or any on-premise network. Renumbering a live VPC means rebuilding it --
    CIDRs cannot be changed after creation, only extended with secondary blocks.
  EOT
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.cidr_block, 0))
    error_message = "cidr_block must be a valid IPv4 CIDR."
  }

  validation {
    condition     = tonumber(split("/", var.cidr_block)[1]) <= 20
    error_message = "cidr_block must be /20 or larger; anything smaller cannot be split into three tiers across multiple AZs."
  }
}

variable "availability_zone_count" {
  description = <<-EOT
    How many AZs to span.

    Two is the minimum for an ALB and for RDS Multi-AZ. Three is the right
    default for production: it survives one AZ failure while keeping quorum for
    anything that needs it, and it lets you lose an AZ without losing a third of
    capacity if you size for N+1.
  EOT
  type        = number
  default     = 3

  validation {
    condition     = var.availability_zone_count >= 2 && var.availability_zone_count <= 6
    error_message = "availability_zone_count must be between 2 and 6."
  }
}

variable "single_nat_gateway" {
  description = <<-EOT
    Use one NAT gateway for all private subnets instead of one per AZ.

    This is the biggest cost/resilience dial in the module.

      true  -- ~$33/month. One AZ failure takes egress away from every private
               subnet. Correct for dev and staging.
      false -- ~$33/month PER AZ, plus cross-AZ data transfer disappears.
               An AZ failure only affects that AZ. Correct for production.

    NAT gateways are among the most expensive things people accidentally leave
    running, and per-GB processing charges often exceed the hourly rate. Set
    this to true anywhere availability does not justify the spend.
  EOT
  type        = bool
  default     = false
}

variable "enable_flow_logs" {
  description = <<-EOT
    Send VPC flow logs to CloudWatch Logs.

    The first thing any incident responder asks for, and impossible to obtain
    retroactively -- if flow logs were off during the incident, that traffic is
    simply gone. Cheap relative to the cost of not having them.
  EOT
  type        = bool
  default     = true
}

variable "flow_log_retention_days" {
  description = "Retention for VPC flow logs, in days."
  type        = number
  default     = 30

  validation {
    condition = contains(
      [0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.flow_log_retention_days
    )
    error_message = "flow_log_retention_days must be a value CloudWatch Logs accepts (0 = never expire)."
  }
}

variable "flow_log_traffic_type" {
  description = <<-EOT
    Which traffic to log: ACCEPT, REJECT or ALL.

    REJECT alone is tempting because it is cheap and surfaces misconfigured
    security groups. ALL is what you actually want during an incident, because
    the question is usually 'what did this host talk to', not 'what was blocked'.
  EOT
  type        = string
  default     = "ALL"

  validation {
    condition     = contains(["ACCEPT", "REJECT", "ALL"], var.flow_log_traffic_type)
    error_message = "flow_log_traffic_type must be ACCEPT, REJECT or ALL."
  }
}

variable "enable_s3_gateway_endpoint" {
  description = <<-EOT
    Create a gateway VPC endpoint for S3.

    Gateway endpoints are FREE and route S3 traffic over the AWS backbone
    instead of through the NAT gateway. For any workload that reads or writes S3
    from private subnets -- artifacts, backups, logs -- this removes a per-GB NAT
    processing charge for zero cost and zero downside. There is almost never a
    reason to disable it.
  EOT
  type        = bool
  default     = true
}

variable "enable_interface_endpoints" {
  description = <<-EOT
    Create interface VPC endpoints for SSM, CloudWatch Logs and friends.

    Unlike gateway endpoints these are NOT free (~$7/month each per AZ plus data
    processing), but they let instances in private subnets use Session Manager
    and ship logs without any NAT egress at all. That in turn allows removing
    NAT entirely for workloads that need no other internet access.
  EOT
  type        = bool
  default     = false
}

variable "interface_endpoint_services" {
  description = "Service names for interface endpoints, without the com.amazonaws.<region> prefix."
  type        = list(string)
  default     = ["ssm", "ssmmessages", "ec2messages", "logs", "monitoring"]
}

variable "tags" {
  description = "Tags merged onto every resource in this module."
  type        = map(string)
  default     = {}
}
