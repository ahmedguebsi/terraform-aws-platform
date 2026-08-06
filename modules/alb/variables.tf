variable "name" {
  description = "Name prefix, typically '<project>-<environment>'."
  type        = string

  validation {
    # ALB and target group names are capped at 32 characters by AWS, and this
    # module appends suffixes. Failing here beats failing mid-apply.
    condition     = length(var.name) <= 24
    error_message = "name must be 24 characters or fewer; ALB and target group names are capped at 32 and this module appends suffixes."
  }
}

variable "vpc_id" {
  description = "VPC hosting the load balancer and its targets."
  type        = string
}

variable "subnet_ids" {
  description = "Public subnets for the load balancer. At least two, in different AZs."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "An ALB requires subnets in at least two availability zones."
  }
}

variable "security_group_ids" {
  description = "Security groups for the load balancer."
  type        = list(string)
}

variable "app_port" {
  description = "Port the targets listen on."
  type        = number
  default     = 8000
}

variable "certificate_arn" {
  description = <<-EOT
    ACM certificate for the HTTPS listener.

    When null, the module serves plaintext HTTP only and does NOT redirect.
    That is a development convenience and nothing else -- an environment
    serving real traffic must supply a certificate. `enforce_https` below makes
    that a hard failure rather than a footgun.
  EOT
  type        = string
  default     = null
}

variable "enforce_https" {
  description = <<-EOT
    Refuse to build without a certificate.

    Set true in staging and production so a missing certificate fails the plan
    instead of quietly deploying a plaintext load balancer.
  EOT
  type        = bool
  default     = false
}

variable "ssl_policy" {
  description = <<-EOT
    TLS policy for the HTTPS listener.

    The TLS13 policies negotiate 1.3 where the client supports it and fall back
    to 1.2. Anything permitting TLS 1.0/1.1 fails PCI DSS and most vendor
    security reviews.
  EOT
  type        = string
  default     = "ELBSecurityPolicy-TLS13-1-2-2021-06"

  validation {
    condition     = can(regex("TLS13|TLS-1-2", var.ssl_policy))
    error_message = "ssl_policy must be a TLS 1.2+ policy; older policies permit deprecated protocol versions."
  }
}

variable "internal" {
  description = "Make the load balancer internal (no public IPs)."
  type        = bool
  default     = false
}

variable "enable_deletion_protection" {
  description = <<-EOT
    Prevent the load balancer being deleted via API or Terraform.

    True in production. It converts an accidental `terraform destroy` from an
    outage into a failed apply.
  EOT
  type        = bool
  default     = false
}

variable "idle_timeout" {
  description = <<-EOT
    Seconds an idle connection is held open.

    This must be LOWER than the backend's keep-alive timeout. If the backend
    closes a connection the ALB still believes is open, the next request over it
    fails and the client sees an intermittent 502 with no matching application
    log -- one of the most maddening bugs in this stack.

    The inference service in this platform uses a 65s keep-alive against this
    60s default, giving 5s of margin.
  EOT
  type        = number
  default     = 60

  validation {
    condition     = var.idle_timeout >= 1 && var.idle_timeout <= 4000
    error_message = "idle_timeout must be between 1 and 4000 seconds."
  }
}

variable "access_logs_bucket" {
  description = "S3 bucket for access logs. Null disables them."
  type        = string
  default     = null
}

variable "access_logs_prefix" {
  description = <<-EOT
    Prefix for access log objects.

    Must match the prefix the log bucket's policy grants PutObject on. A
    mismatch means log delivery fails silently -- no error anywhere, just an
    empty bucket.
  EOT
  type        = string
  default     = "alb"
}

variable "health_check_path" {
  description = <<-EOT
    Path the target group probes.

    Point this at a READINESS endpoint, not a liveness one. Readiness answers
    'should traffic come here', which is exactly what a load balancer needs to
    know. A liveness endpoint returns 200 while the app is still loading a model
    or warming a cache, so the ALB sends traffic to an instance that cannot
    serve it.
  EOT
  type        = string
  default     = "/ready"
}

variable "health_check_interval" {
  description = "Seconds between health checks."
  type        = number
  default     = 15
}

variable "health_check_timeout" {
  description = "Seconds to wait for a health check response. Must be below the interval."
  type        = number
  default     = 5
}

variable "healthy_threshold" {
  description = "Consecutive successes before a target is considered healthy."
  type        = number
  default     = 2
}

variable "unhealthy_threshold" {
  description = <<-EOT
    Consecutive failures before a target is removed.

    Low values evict instances during a transient blip; high values keep sending
    traffic to a broken one. With a 15s interval, 3 means roughly 45s to notice.
  EOT
  type        = number
  default     = 3
}

variable "deregistration_delay" {
  description = <<-EOT
    Seconds the ALB waits for in-flight requests before removing a target.

    This is the load balancer half of a zero-downtime deploy. It must be long
    enough for the slowest legitimate request to finish, and the application's
    own graceful shutdown must outlast it -- otherwise the app exits while the
    ALB is still draining connections to it.
  EOT
  type        = number
  default     = 30
}

variable "enable_http2" {
  description = "Enable HTTP/2 between clients and the load balancer."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
