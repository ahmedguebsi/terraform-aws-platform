# Native `terraform test` unit tests for the VPC module.
#
# These use `mock_provider`, so nothing is created in AWS and no credentials are
# needed. They run in seconds in CI and assert the things that are easy to get
# wrong and expensive to discover in production:
#
#   * subnet CIDRs do not overlap between tiers
#   * the database tier has no route off the VPC
#   * NAT gateways land in public subnets, not private
#   * the single_nat_gateway dial actually changes the topology
#   * the default security group has every rule revoked
#
# Run with:  terraform test

mock_provider "aws" {
  # data.aws_availability_zones returns nothing under a mock provider, so the
  # module's slice() would produce an empty AZ list. Supplying a realistic value
  # lets the plan compute real subnet CIDRs, which is the whole point.
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["eu-west-1a", "eu-west-1b", "eu-west-1c", "eu-west-1d"]
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-west-1"
    }
  }

  # mock_provider mocks EVERY data source from the provider, including
  # aws_iam_policy_document -- which normally renders locally. Without a valid
  # JSON default here, aws_iam_role rejects the mocked placeholder with
  # "assume_role_policy contains an invalid JSON policy".
  #
  # Consequence worth stating: policy CONTENT cannot be asserted in these tests,
  # because any assertion would be inspecting this mock rather than the real
  # document. Policy scoping is checked by tflint/trivy/checkov in CI instead.
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  # Under `command = apply`, mocked resources get random strings for every
  # computed attribute -- including ARNs, which downstream resources then reject
  # as malformed. Supplying well-formed ARNs keeps the apply realistic. They are
  # distinct per resource type, so an assertion comparing two of them still
  # catches miswiring.
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-west-1:123456789012:log-group:mock-flow-logs"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock-flow-logs"
    }
  }
}

variables {
  name = "test-vpc"
}

# ---------------------------------------------------------------------------
run "defaults_create_three_tiers_across_three_azs" {
  command = plan

  assert {
    condition     = length(aws_subnet.public) == 3
    error_message = "expected one public subnet per AZ"
  }

  assert {
    condition     = length(aws_subnet.private) == 3
    error_message = "expected one private subnet per AZ"
  }

  assert {
    condition     = length(aws_subnet.database) == 3
    error_message = "expected one database subnet per AZ"
  }

  assert {
    condition     = aws_vpc.this.enable_dns_hostnames && aws_vpc.this.enable_dns_support
    error_message = "DNS support and hostnames are required for VPC endpoint private DNS and RDS resolution"
  }
}

# ---------------------------------------------------------------------------
run "subnet_tiers_do_not_overlap" {
  command = plan

  # The private tier uses /20s starting at index 0; public and database use /24s
  # high in the range. A regression that renumbered any tier would collide here.
  assert {
    condition = length(setintersection(
      toset(local.private_subnet_cidrs),
      toset(local.public_subnet_cidrs),
    )) == 0
    error_message = "private and public subnet CIDRs overlap"
  }

  assert {
    condition = length(setintersection(
      toset(local.private_subnet_cidrs),
      toset(local.database_subnet_cidrs),
    )) == 0
    error_message = "private and database subnet CIDRs overlap"
  }

  assert {
    condition = length(setintersection(
      toset(local.public_subnet_cidrs),
      toset(local.database_subnet_cidrs),
    )) == 0
    error_message = "public and database subnet CIDRs overlap"
  }

  # Private gets /20 (room to scale), public and database get /24 (a few ENIs).
  assert {
    condition     = alltrue([for c in local.private_subnet_cidrs : endswith(c, "/20")])
    error_message = "private subnets should be /20 so the app tier has room to grow"
  }

  assert {
    condition     = alltrue([for c in local.public_subnet_cidrs : endswith(c, "/24")])
    error_message = "public subnets should be /24"
  }
}

# ---------------------------------------------------------------------------
run "public_subnets_do_not_auto_assign_public_ips" {
  command = plan

  # Auto-assign is how instances end up internet-reachable by accident.
  assert {
    condition     = alltrue([for s in aws_subnet.public : s.map_public_ip_on_launch == false])
    error_message = "public subnets must not auto-assign public IPs"
  }
}

# ---------------------------------------------------------------------------
run "nat_gateways_live_in_public_subnets" {
  # `apply`, not `plan`: subnet ids are unknown until after apply, so a plan
  # cannot evaluate this. Under mock_provider an apply is still entirely
  # offline -- the provider fabricates ids and nothing reaches AWS.
  command = apply

  # A NAT gateway in a private subnet has no route to the IGW and silently
  # provides no egress at all. This is a classic and very confusing mistake.
  assert {
    condition = alltrue([
      for ngw in aws_nat_gateway.this :
      contains(aws_subnet.public[*].id, ngw.subnet_id)
    ])
    error_message = "NAT gateways must be placed in public subnets"
  }
}

# ---------------------------------------------------------------------------
run "production_topology_uses_one_nat_per_az" {
  command = plan

  variables {
    single_nat_gateway = false
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 3
    error_message = "expected one NAT gateway per AZ when single_nat_gateway is false"
  }

  assert {
    condition     = length(aws_eip.nat) == 3
    error_message = "expected one EIP per NAT gateway"
  }
}

# ---------------------------------------------------------------------------
run "cost_saving_topology_uses_a_single_nat" {
  command = apply # asserts on resolved nat_gateway_id

  variables {
    single_nat_gateway = true
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 1
    error_message = "expected exactly one NAT gateway when single_nat_gateway is true"
  }

  # Route tables stay per-AZ regardless, so flipping this flag later is a route
  # change rather than a route-table replacement.
  assert {
    condition     = length(aws_route_table.private) == 3
    error_message = "private route tables should remain per-AZ even with a shared NAT gateway"
  }

  assert {
    condition = alltrue([
      for r in aws_route.private_nat : r.nat_gateway_id == aws_nat_gateway.this[0].id
    ])
    error_message = "every private route should point at the single NAT gateway"
  }
}

# ---------------------------------------------------------------------------
run "database_tier_has_no_default_route" {
  command = apply # asserts on resolved route table ids

  # The defining property of the database tier. A compromised RDS instance
  # cannot reach the internet because there is no path, which is a stronger
  # guarantee than a security group rule.
  assert {
    condition     = length([for r in aws_route.private_nat : r if r.route_table_id == aws_route_table.database.id]) == 0
    error_message = "the database route table must not have a NAT route"
  }

  assert {
    condition = alltrue([
      for a in aws_route_table_association.database :
      a.route_table_id == aws_route_table.database.id
    ])
    error_message = "database subnets must associate with the isolated database route table"
  }
}

# ---------------------------------------------------------------------------
run "default_security_group_is_stripped" {
  command = plan

  # The default SG cannot be deleted and allows all traffic between members.
  # Revoking every rule is the only way to make it safe.
  assert {
    condition     = length(aws_default_security_group.this.ingress) == 0
    error_message = "the default security group must have no ingress rules"
  }

  assert {
    condition     = length(aws_default_security_group.this.egress) == 0
    error_message = "the default security group must have no egress rules"
  }
}

# ---------------------------------------------------------------------------
run "s3_gateway_endpoint_covers_private_and_database" {
  command = plan

  # Gateway endpoints are free and remove per-GB NAT processing charges for S3.
  assert {
    condition     = length(aws_vpc_endpoint.s3) == 1
    error_message = "the S3 gateway endpoint should be enabled by default"
  }

  assert {
    condition     = length(aws_vpc_endpoint.s3[0].route_table_ids) == 4
    error_message = "the S3 endpoint should attach to all 3 private route tables plus the database one"
  }
}

# ---------------------------------------------------------------------------
run "flow_logs_write_to_a_dedicated_log_group" {
  command = apply # asserts on resolved ARNs

  assert {
    condition     = length(aws_flow_log.this) == 1
    error_message = "flow logs should be enabled by default"
  }

  assert {
    condition     = aws_flow_log.this[0].traffic_type == "ALL"
    error_message = "flow logs should capture ALL traffic; REJECT-only misses the question you actually ask during an incident"
  }

  # Wiring, not policy content: the flow log must target the log group this
  # module created, with the role this module created. A regression that pointed
  # it at a shared group or dropped the role would fail here.
  assert {
    condition     = aws_flow_log.this[0].log_destination == aws_cloudwatch_log_group.flow_logs[0].arn
    error_message = "flow logs must write to this module's own log group"
  }

  assert {
    condition     = aws_flow_log.this[0].iam_role_arn == aws_iam_role.flow_logs[0].arn
    error_message = "flow logs must use this module's own role"
  }

  # Retention must be finite, or flow logs accumulate cost forever.
  assert {
    condition     = aws_cloudwatch_log_group.flow_logs[0].retention_in_days > 0
    error_message = "flow log retention must be set; unbounded retention grows cost without limit"
  }
}

# ---------------------------------------------------------------------------
run "flow_logs_can_be_disabled" {
  command = plan

  variables {
    enable_flow_logs = false
  }

  assert {
    condition     = length(aws_flow_log.this) == 0
    error_message = "enable_flow_logs=false should create no flow log"
  }

  assert {
    condition     = length(aws_iam_role.flow_logs) == 0
    error_message = "the flow log role should not be created when flow logs are disabled"
  }
}

# ---------------------------------------------------------------------------
run "two_az_minimum_is_supported" {
  command = plan

  variables {
    availability_zone_count = 2
  }

  assert {
    condition     = length(aws_subnet.private) == 2
    error_message = "two AZs should be a valid configuration (ALB and RDS Multi-AZ minimum)"
  }
}

# ---------------------------------------------------------------------------
run "rejects_a_vpc_cidr_too_small_to_subnet" {
  command = plan

  variables {
    cidr_block = "10.0.0.0/24"
  }

  expect_failures = [var.cidr_block]
}

# ---------------------------------------------------------------------------
run "rejects_a_single_az" {
  command = plan

  variables {
    availability_zone_count = 1
  }

  expect_failures = [var.availability_zone_count]
}
