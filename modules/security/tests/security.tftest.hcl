# Unit tests for the security module.
#
# These assert the network policy itself, which is the part that turns into a
# breach when it is wrong. Offline: mock_provider means nothing reaches AWS.

mock_provider "aws" {}

variables {
  name           = "test"
  vpc_id         = "vpc-0123456789abcdef0"
  vpc_cidr_block = "10.0.0.0/16"
}

# ---------------------------------------------------------------------------
run "app_tier_is_only_reachable_from_the_load_balancer" {
  command = apply

  # The single most important property in the module. If anything else can
  # reach the app tier, the load balancer has stopped being a control.
  assert {
    condition     = aws_vpc_security_group_ingress_rule.app_from_alb.referenced_security_group_id == aws_security_group.alb.id
    error_message = "app ingress must reference the ALB security group"
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.app_from_alb.cidr_ipv4 == null
    error_message = "app ingress must not use a CIDR; instances are ephemeral under an ASG, so a CIDR rule is either too broad or immediately stale"
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.app_from_alb.from_port == var.app_port
    error_message = "app ingress must be scoped to the application port"
  }
}

# ---------------------------------------------------------------------------
run "database_is_only_reachable_from_the_app_tier" {
  command = apply

  assert {
    condition     = aws_vpc_security_group_ingress_rule.database_from_app.referenced_security_group_id == aws_security_group.app.id
    error_message = "database ingress must reference the app security group"
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.database_from_app.cidr_ipv4 == null
    error_message = "database ingress must not be CIDR-based"
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.database_from_app.from_port == var.database_port
    error_message = "database ingress must be scoped to the database port"
  }
}

# ---------------------------------------------------------------------------
run "database_cannot_initiate_outbound_connections" {
  command = apply

  # Security groups are stateful, so responses to inbound queries still flow.
  # What this blocks is connections the database ITSELF starts -- the
  # exfiltration path.
  #
  # Terraform tests cannot assert "no resource of type X targets Y exists",
  # only that the ones that DO exist target something else. So this enumerates
  # every egress rule in the module and asserts none belongs to the database
  # group. Adding a brand-new egress rule would slip past it; the comment in
  # main.tf and the trivy/checkov pass in CI are the other two layers.
  assert {
    condition = alltrue([
      aws_vpc_security_group_egress_rule.alb_to_app.security_group_id != aws_security_group.database.id,
      aws_vpc_security_group_egress_rule.app_https.security_group_id != aws_security_group.database.id,
      aws_vpc_security_group_egress_rule.app_dns_udp.security_group_id != aws_security_group.database.id,
      aws_vpc_security_group_egress_rule.app_dns_tcp.security_group_id != aws_security_group.database.id,
      aws_vpc_security_group_egress_rule.app_to_database.security_group_id != aws_security_group.database.id,
    ])
    error_message = "the database security group must have no egress rules"
  }

  # The reachable direction is app -> database, never the reverse.
  assert {
    condition     = aws_vpc_security_group_egress_rule.app_to_database.security_group_id == aws_security_group.app.id
    error_message = "the app-to-database egress rule must belong to the app group"
  }
}

# ---------------------------------------------------------------------------
run "alb_egress_is_scoped_to_the_app_tier" {
  command = apply

  # AWS's default egress rule is allow-all. Replacing it means a compromised
  # ALB cannot be used to reach arbitrary hosts.
  assert {
    condition     = aws_vpc_security_group_egress_rule.alb_to_app.referenced_security_group_id == aws_security_group.app.id
    error_message = "ALB egress must target the app security group, not 0.0.0.0/0"
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.alb_to_app.to_port == var.app_port
    error_message = "ALB egress must be scoped to the application port"
  }
}

# ---------------------------------------------------------------------------
run "app_egress_is_scoped_rather_than_allow_all" {
  command = plan

  assert {
    condition     = aws_vpc_security_group_egress_rule.app_https.from_port == 443
    error_message = "app egress to the internet should be HTTPS only"
  }

  # DNS is easy to forget and breaks everything else when missing.
  assert {
    condition     = aws_vpc_security_group_egress_rule.app_dns_udp.cidr_ipv4 == var.vpc_cidr_block
    error_message = "DNS egress should be scoped to the VPC resolver, not the internet"
  }
}

# ---------------------------------------------------------------------------
run "https_ingress_is_created_per_source_cidr" {
  command = plan

  variables {
    ingress_cidrs = ["203.0.113.0/24", "198.51.100.0/24"]
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb_https) == 2
    error_message = "expected one HTTPS ingress rule per source CIDR"
  }
}

# ---------------------------------------------------------------------------
run "http_listener_can_be_disabled" {
  command = plan

  variables {
    enable_http_listener = false
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb_http_redirect) == 0
    error_message = "port 80 should not be opened when the HTTP listener is disabled"
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb_https) == 1
    error_message = "HTTPS must remain open regardless"
  }
}

# ---------------------------------------------------------------------------
run "no_bastion_by_default" {
  command = plan

  # SSM Session Manager gives audited shell access with no inbound port and no
  # key to manage. A bastion is a host somebody has to patch.
  assert {
    condition     = length(aws_security_group.bastion) == 0
    error_message = "no bastion should be created by default"
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.app_ssh_from_bastion) == 0
    error_message = "the app tier should have no SSH ingress by default"
  }
}

# ---------------------------------------------------------------------------
run "bastion_ssh_is_restricted_when_enabled" {
  command = plan

  variables {
    allow_bastion_access  = true
    bastion_ingress_cidrs = ["203.0.113.0/24"]
  }

  assert {
    condition     = length(aws_security_group.bastion) == 1
    error_message = "a bastion group should exist when enabled"
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.bastion_ssh) == 1
    error_message = "expected one SSH rule per allowed CIDR"
  }
}

# ---------------------------------------------------------------------------
run "rejects_world_open_bastion_ssh" {
  command = plan

  variables {
    allow_bastion_access  = true
    bastion_ingress_cidrs = ["0.0.0.0/0"]
  }

  # SSH open to the internet is the single most exploited misconfiguration in
  # cloud infrastructure. The variable validation refuses it outright.
  expect_failures = [var.bastion_ingress_cidrs]
}

# ---------------------------------------------------------------------------
run "rejects_empty_ingress_cidrs" {
  command = plan

  variables {
    ingress_cidrs = []
  }

  expect_failures = [var.ingress_cidrs]
}

# ---------------------------------------------------------------------------
run "rejects_a_malformed_cidr" {
  command = plan

  variables {
    ingress_cidrs = ["not-a-cidr"]
  }

  expect_failures = [var.ingress_cidrs]
}
