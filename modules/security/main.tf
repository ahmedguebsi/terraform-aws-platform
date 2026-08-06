# All security groups for the platform, in one place.
#
# ## Why one module rather than each module owning its own SG
#
# Security group rules describe *relationships between tiers*: the ALB may reach
# the app, the app may reach the database, nothing else may reach either. If the
# ALB module owned the ALB group and the compute module owned the app group,
# then "ALB may reach app" would need a rule in one module referencing a group
# id from the other -- and the reverse rule creates a dependency cycle between
# modules that Terraform cannot resolve.
#
# The usual workaround is to pass ids around as variables and hope the graph
# stays acyclic. Putting the whole tier-to-tier policy in one module instead
# means the network policy is readable as a single artifact, which is also how
# you want to present it to a reviewer or an auditor.
#
# ## Referencing groups, not CIDRs
#
# Every tier-to-tier rule below uses `referenced_security_group_id`. That means
# "traffic from anything in this group", regardless of its IP. Instances come
# and go under an ASG, so a CIDR-based rule would either be too broad (the whole
# subnet, including anything else that lands there) or immediately stale.
#
# ## Separate rule resources, not inline blocks
#
# `aws_vpc_security_group_ingress_rule` rather than inline `ingress` blocks. The
# inline form is authoritative for the entire group, so any rule added
# out-of-band is silently reverted on the next apply -- which sounds desirable
# until an incident responder's emergency rule vanishes. Separate rule resources
# also produce readable plans: adding one rule shows as one resource, not a
# whole-group diff.

locals {
  tags = merge({ Module = "security" }, var.tags)
}

# ---------------------------------------------------------------------------
# Load balancer
# ---------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${var.name}-alb"
  description = "Public ingress to the application load balancer"
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-alb", Tier = "public" })

  # Security groups cannot be deleted while an ENI still references them, and
  # AWS is slow to release ENIs. Creating the replacement first makes rule
  # changes non-disruptive.
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  for_each = toset(var.ingress_cidrs)

  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from ${each.value}"
  cidr_ipv4         = each.value
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"

  tags = local.tags
}

# Port 80 exists only so the ALB can 301 to HTTPS. No application traffic is
# served over it.
resource "aws_vpc_security_group_ingress_rule" "alb_http_redirect" {
  for_each = var.enable_http_listener ? toset(var.ingress_cidrs) : []

  security_group_id = aws_security_group.alb.id
  description       = "HTTP from ${each.value} (redirects to HTTPS)"
  cidr_ipv4         = each.value
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"

  tags = local.tags
}

# Egress restricted to the app port on the app group. The default AWS egress
# rule is allow-all; replacing it means a compromised ALB cannot be used to
# reach arbitrary hosts.
resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward to application instances"
  referenced_security_group_id = aws_security_group.app.id
  from_port                    = var.app_port
  to_port                      = var.app_port
  ip_protocol                  = "tcp"

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Application tier
# ---------------------------------------------------------------------------
resource "aws_security_group" "app" {
  name        = "${var.name}-app"
  description = "Application instances behind the load balancer"
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-app", Tier = "private" })

  lifecycle {
    create_before_destroy = true
  }
}

# The ONLY inbound path to the app tier. No CIDR rule, no SSH, nothing else.
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "Application traffic from the load balancer"
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = var.app_port
  to_port                      = var.app_port
  ip_protocol                  = "tcp"

  tags = local.tags
}

# Outbound HTTPS for package installs, API calls, SSM and CloudWatch. Scoped to
# 443 rather than allow-all: it still permits everything the instance
# legitimately needs while blocking the plaintext and odd-port callbacks that
# malware favours.
resource "aws_vpc_security_group_egress_rule" "app_https" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS to the internet and AWS APIs"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"

  tags = local.tags
}

# DNS. Without this the instance resolves nothing and every other rule is moot.
# Scoped to the VPC because the VPC resolver lives at the base of the CIDR + 2.
resource "aws_vpc_security_group_egress_rule" "app_dns_udp" {
  security_group_id = aws_security_group.app.id
  description       = "DNS to the VPC resolver"
  cidr_ipv4         = var.vpc_cidr_block
  from_port         = 53
  to_port           = 53
  ip_protocol       = "udp"

  tags = local.tags
}

resource "aws_vpc_security_group_egress_rule" "app_dns_tcp" {
  security_group_id = aws_security_group.app.id
  description       = "DNS over TCP to the VPC resolver (large responses)"
  cidr_ipv4         = var.vpc_cidr_block
  from_port         = 53
  to_port           = 53
  ip_protocol       = "tcp"

  tags = local.tags
}

resource "aws_vpc_security_group_egress_rule" "app_to_database" {
  security_group_id            = aws_security_group.app.id
  description                  = "Database connections"
  referenced_security_group_id = aws_security_group.database.id
  from_port                    = var.database_port
  to_port                      = var.database_port
  ip_protocol                  = "tcp"

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Database tier
# ---------------------------------------------------------------------------
resource "aws_security_group" "database" {
  name        = "${var.name}-database"
  description = "RDS instances"
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-database", Tier = "database" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "database_from_app" {
  security_group_id            = aws_security_group.database.id
  description                  = "Database connections from application instances"
  referenced_security_group_id = aws_security_group.app.id
  from_port                    = var.database_port
  to_port                      = var.database_port
  ip_protocol                  = "tcp"

  tags = local.tags
}

# No egress rules at all.
#
# A database has no reason to initiate an outbound connection. Security groups
# are stateful, so responses to inbound queries flow back regardless of egress
# rules -- this only blocks connections the database itself starts, which is
# exactly the exfiltration path you want closed. Combined with the database
# subnets having no route off the VPC, that is defence in depth rather than a
# single control.

# ---------------------------------------------------------------------------
# Bastion (opt-in, discouraged)
# ---------------------------------------------------------------------------
resource "aws_security_group" "bastion" {
  count = var.allow_bastion_access ? 1 : 0

  name        = "${var.name}-bastion"
  description = "Jump host. Prefer SSM Session Manager."
  vpc_id      = var.vpc_id

  tags = merge(local.tags, { Name = "${var.name}-bastion", Tier = "public" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "bastion_ssh" {
  for_each = var.allow_bastion_access ? toset(var.bastion_ingress_cidrs) : []

  security_group_id = aws_security_group.bastion[0].id
  description       = "SSH from ${each.value}"
  cidr_ipv4         = each.value
  from_port         = 22
  to_port           = 22
  ip_protocol       = "tcp"

  tags = local.tags
}

resource "aws_vpc_security_group_egress_rule" "bastion_to_app" {
  count = var.allow_bastion_access ? 1 : 0

  security_group_id            = aws_security_group.bastion[0].id
  description                  = "SSH to application instances"
  referenced_security_group_id = aws_security_group.app.id
  from_port                    = 22
  to_port                      = 22
  ip_protocol                  = "tcp"

  tags = local.tags
}

resource "aws_vpc_security_group_ingress_rule" "app_ssh_from_bastion" {
  count = var.allow_bastion_access ? 1 : 0

  security_group_id            = aws_security_group.app.id
  description                  = "SSH from the bastion"
  referenced_security_group_id = aws_security_group.bastion[0].id
  from_port                    = 22
  to_port                      = 22
  ip_protocol                  = "tcp"

  tags = local.tags
}
