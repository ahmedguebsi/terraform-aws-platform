# Application Load Balancer, target group and listeners.
#
# The target group lives here rather than in the compute module on purpose: the
# ASG attaches to it, so putting it in compute would make the ALB depend on
# compute. That inverts the natural dependency and means you cannot replace the
# ASG without touching the load balancer.

locals {
  has_certificate = var.certificate_arn != null
  tags            = merge({ Module = "alb" }, var.tags)
}

# Fail the plan rather than silently deploying plaintext in an environment that
# asked for HTTPS. A precondition is the right tool because the condition spans
# two variables, which a single `validation` block cannot express.
resource "terraform_data" "https_guard" {
  lifecycle {
    precondition {
      condition     = !var.enforce_https || local.has_certificate
      error_message = "enforce_https is true but certificate_arn is null. Supply an ACM certificate, or set enforce_https = false for a development environment."
    }
  }
}

resource "aws_lb" "this" {
  name               = "${var.name}-alb"
  load_balancer_type = "application"
  internal           = var.internal
  subnets            = var.subnet_ids
  security_groups    = var.security_group_ids

  idle_timeout               = var.idle_timeout
  enable_http2               = var.enable_http2
  enable_deletion_protection = var.enable_deletion_protection

  # Rejects requests with malformed headers instead of forwarding them. This is
  # what prevents HTTP request smuggling, where a crafted header set is parsed
  # one way by the ALB and another by the backend. AWS defaults it OFF for
  # backwards compatibility; there is no good reason to leave it off.
  drop_invalid_header_fields = true

  # Spreads requests across targets in every AZ rather than only the AZ that
  # received the connection. Free for ALBs, and without it an uneven instance
  # distribution produces uneven load.
  enable_cross_zone_load_balancing = true

  dynamic "access_logs" {
    for_each = var.access_logs_bucket != null ? [1] : []

    content {
      bucket  = var.access_logs_bucket
      prefix  = var.access_logs_prefix
      enabled = true
    }
  }

  tags = merge(local.tags, { Name = "${var.name}-alb" })
}

# ---------------------------------------------------------------------------
# Target group
# ---------------------------------------------------------------------------
resource "aws_lb_target_group" "this" {
  # name_prefix rather than name, paired with create_before_destroy. Several
  # target group attributes force replacement, and a fixed name makes that
  # impossible: the replacement cannot be created while the old one still holds
  # the name, and the old one cannot be deleted while a listener references it.
  # The prefix breaks that deadlock. AWS caps it at 6 characters.
  name_prefix = "tg-"

  vpc_id      = var.vpc_id
  port        = var.app_port
  protocol    = "HTTP"
  target_type = "instance"

  # How long the ALB keeps sending in-flight requests to a target that is being
  # removed. The application's own graceful shutdown must OUTLAST this, or it
  # exits while the ALB is still draining connections to it.
  deregistration_delay = var.deregistration_delay

  health_check {
    enabled             = true
    path                = var.health_check_path
    protocol            = "HTTP"
    port                = "traffic-port"
    matcher             = "200"
    interval            = var.health_check_interval
    timeout             = var.health_check_timeout
    healthy_threshold   = var.healthy_threshold
    unhealthy_threshold = var.unhealthy_threshold
  }

  # Off deliberately. Sticky sessions defeat even load distribution and mask
  # state that should not be on the instance in the first place. Enable only
  # for an application that genuinely cannot be made stateless.
  stickiness {
    enabled = false
    type    = "lb_cookie"
  }

  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = var.health_check_timeout < var.health_check_interval
      error_message = "health_check_timeout must be less than health_check_interval, or checks overlap and a slow target is marked unhealthy by a check that had not finished."
    }
  }

  tags = merge(local.tags, { Name = "${var.name}-tg" })
}

# ---------------------------------------------------------------------------
# Listeners
# ---------------------------------------------------------------------------
# HTTPS, when a certificate exists.
resource "aws_lb_listener" "https" {
  count = local.has_certificate ? 1 : 0

  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = var.ssl_policy
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  tags = local.tags
}

# Port 80. Redirects to HTTPS when a certificate exists; otherwise forwards
# directly, which is the development-only path.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  dynamic "default_action" {
    for_each = local.has_certificate ? [1] : []

    content {
      type = "redirect"

      redirect {
        port     = "443"
        protocol = "HTTPS"
        # 301, not 302. A permanent redirect is cached by the browser, so
        # returning clients go straight to HTTPS and never send a plaintext
        # request carrying a session cookie.
        status_code = "HTTP_301"
      }
    }
  }

  dynamic "default_action" {
    for_each = local.has_certificate ? [] : [1]

    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.this.arn
    }
  }

  tags = local.tags
}

# Host-header allowlisting is deliberately NOT implemented here.
#
# It is a reasonable control -- rejecting requests whose Host does not match a
# known name blocks trivial reconnaissance against the load balancer's own DNS
# name. But an ALB listener rule expresses "match these hosts", not "reject
# everything else", so doing it correctly means an explicit allowlist plus a
# lower-priority catch-all deny, and getting the priorities backwards 403s all
# production traffic.
#
# That belongs in a follow-up with its own tests, not bolted on here. If you
# need it now, put it in front of the ALB at CloudFront or WAF, where host
# filtering is a first-class concept.
