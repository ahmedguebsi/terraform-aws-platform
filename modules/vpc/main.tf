# Three-tier VPC.
#
#   public    ALB and NAT gateways. Route to the internet gateway.
#   private   Application instances. Egress via NAT, no inbound from internet.
#   database  RDS. NO route off the VPC at all -- not even outbound.
#
# The database tier having no NAT route is the point of separating it from
# private. A compromised database instance cannot exfiltrate to the internet or
# pull down a payload, because there is no path. That is a stronger guarantee
# than a security group rule, which is one careless edit away from being wrong.

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name = "opt-in-status"
    # Local Zones and Wavelength Zones appear here but do not support most
    # services. Restricting to standard AZs avoids a confusing failure later.
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = slice(
    data.aws_availability_zones.available.names,
    0,
    var.availability_zone_count,
  )

  # Subnet addressing. Sized by expected density rather than symmetry:
  #
  #   private   /20 per AZ (4091 usable) -- the app tier scales, give it room
  #   public    /24 per AZ (251 usable)  -- only ALB and NAT ENIs live here
  #   database  /24 per AZ (251 usable)  -- a handful of RDS ENIs
  #
  # Public and database are placed high in the range (index 200+, 210+) so the
  # private tier can grow downward without ever colliding with them. AWS caps a
  # region at 6 AZs, so private indices stay well below 200.
  #
  # AWS reserves 5 addresses in every subnet: network, VPC router, DNS, future
  # use, broadcast. Hence 251 usable in a /24, not 256.
  private_subnet_cidrs  = [for i in range(var.availability_zone_count) : cidrsubnet(var.cidr_block, 4, i)]
  public_subnet_cidrs   = [for i in range(var.availability_zone_count) : cidrsubnet(var.cidr_block, 8, 200 + i)]
  database_subnet_cidrs = [for i in range(var.availability_zone_count) : cidrsubnet(var.cidr_block, 8, 210 + i)]

  nat_gateway_count = var.single_nat_gateway ? 1 : var.availability_zone_count

  tags = merge({ Module = "vpc" }, var.tags)
}

# ---------------------------------------------------------------------------
# VPC
# ---------------------------------------------------------------------------
resource "aws_vpc" "this" {
  cidr_block = var.cidr_block

  # Both are required for private DNS on VPC endpoints and for RDS endpoint
  # resolution. Disabling either breaks things in ways that are hard to trace.
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.tags, { Name = var.name })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${var.name}-igw" })
}

# ---------------------------------------------------------------------------
# Subnets
# ---------------------------------------------------------------------------
resource "aws_subnet" "public" {
  count = var.availability_zone_count

  vpc_id            = aws_vpc.this.id
  cidr_block        = local.public_subnet_cidrs[count.index]
  availability_zone = local.azs[count.index]

  # Deliberately false. Auto-assigning public IPs to everything launched here is
  # how instances end up internet-reachable by accident. The ALB and NAT gateway
  # get their addresses explicitly; nothing else belongs in these subnets.
  map_public_ip_on_launch = false

  tags = merge(local.tags, {
    Name = "${var.name}-public-${local.azs[count.index]}"
    Tier = "public"
    # Consumed by the AWS Load Balancer Controller if this VPC ever hosts EKS.
    "kubernetes.io/role/elb" = "1"
  })
}

resource "aws_subnet" "private" {
  count = var.availability_zone_count

  vpc_id            = aws_vpc.this.id
  cidr_block        = local.private_subnet_cidrs[count.index]
  availability_zone = local.azs[count.index]

  tags = merge(local.tags, {
    Name                              = "${var.name}-private-${local.azs[count.index]}"
    Tier                              = "private"
    "kubernetes.io/role/internal-elb" = "1"
  })
}

resource "aws_subnet" "database" {
  count = var.availability_zone_count

  vpc_id            = aws_vpc.this.id
  cidr_block        = local.database_subnet_cidrs[count.index]
  availability_zone = local.azs[count.index]

  tags = merge(local.tags, {
    Name = "${var.name}-database-${local.azs[count.index]}"
    Tier = "database"
  })
}

resource "aws_db_subnet_group" "this" {
  name        = "${var.name}-db"
  description = "Database subnets for ${var.name}"
  subnet_ids  = aws_subnet.database[*].id

  tags = merge(local.tags, { Name = "${var.name}-db" })
}

# ---------------------------------------------------------------------------
# NAT
# ---------------------------------------------------------------------------
resource "aws_eip" "nat" {
  count = local.nat_gateway_count

  domain = "vpc"
  tags   = merge(local.tags, { Name = "${var.name}-nat-${count.index}" })

  # An EIP allocated before the IGW exists cannot be associated with a NAT
  # gateway in this VPC. Terraform does not infer the dependency.
  depends_on = [aws_internet_gateway.this]
}

resource "aws_nat_gateway" "this" {
  count = local.nat_gateway_count

  allocation_id = aws_eip.nat[count.index].id
  # NAT gateways live in PUBLIC subnets. Placing one in a private subnet is a
  # classic mistake: it has no route to the IGW, so it silently provides no
  # egress at all.
  subnet_id = aws_subnet.public[count.index].id

  tags = merge(local.tags, { Name = "${var.name}-nat-${local.azs[count.index]}" })

  depends_on = [aws_internet_gateway.this]
}

# ---------------------------------------------------------------------------
# Routing
# ---------------------------------------------------------------------------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${var.name}-public" })
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  count = var.availability_zone_count

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# One private route table per AZ even when sharing a single NAT gateway. This
# costs nothing and means flipping single_nat_gateway from true to false is a
# route change rather than a route-table replacement.
resource "aws_route_table" "private" {
  count = var.availability_zone_count

  vpc_id = aws_vpc.this.id
  tags = merge(local.tags, {
    Name = "${var.name}-private-${local.azs[count.index]}"
  })
}

resource "aws_route" "private_nat" {
  count = var.availability_zone_count

  route_table_id         = aws_route_table.private[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  # With one NAT gateway every AZ routes through index 0; with per-AZ gateways
  # each routes through its own, keeping traffic in-AZ and avoiding cross-AZ
  # data transfer charges.
  nat_gateway_id = aws_nat_gateway.this[var.single_nat_gateway ? 0 : count.index].id
}

resource "aws_route_table_association" "private" {
  count = var.availability_zone_count

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

# Database route table has NO default route. Local VPC routing only. This is the
# tier's defining property, not an oversight.
resource "aws_route_table" "database" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${var.name}-database" })
}

resource "aws_route_table_association" "database" {
  count = var.availability_zone_count

  subnet_id      = aws_subnet.database[count.index].id
  route_table_id = aws_route_table.database.id
}

# ---------------------------------------------------------------------------
# Default security group
# ---------------------------------------------------------------------------
# Every VPC gets a default security group that allows all traffic between its
# members. It cannot be deleted, so the only way to make it safe is to strip
# every rule -- which is what this does. Anything that ends up in it by accident
# then has no connectivity, rather than unrestricted connectivity.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  # No ingress or egress blocks: revokes all rules.

  tags = merge(local.tags, {
    Name = "${var.name}-default-do-not-use"
  })
}

# ---------------------------------------------------------------------------
# VPC endpoints
# ---------------------------------------------------------------------------
resource "aws_vpc_endpoint" "s3" {
  count = var.enable_s3_gateway_endpoint ? 1 : 0

  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"

  # Attached to the private and database route tables. Public subnets already
  # reach S3 via the IGW at no NAT cost.
  route_table_ids = concat(
    aws_route_table.private[*].id,
    [aws_route_table.database.id],
  )

  tags = merge(local.tags, { Name = "${var.name}-s3" })
}

data "aws_region" "current" {}

resource "aws_security_group" "endpoints" {
  count = var.enable_interface_endpoints ? 1 : 0

  name        = "${var.name}-vpce"
  description = "Interface VPC endpoints for ${var.name}"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.tags, { Name = "${var.name}-vpce" })
}

# Only HTTPS from inside the VPC. Interface endpoints are ENIs with private
# addresses; nothing outside the VPC can reach them, but scoping ingress to the
# VPC CIDR keeps the intent explicit.
resource "aws_vpc_security_group_ingress_rule" "endpoints_https" {
  count = var.enable_interface_endpoints ? 1 : 0

  security_group_id = aws_security_group.endpoints[0].id
  description       = "HTTPS from within the VPC"
  cidr_ipv4         = aws_vpc.this.cidr_block
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_endpoint" "interface" {
  for_each = var.enable_interface_endpoints ? toset(var.interface_endpoint_services) : []

  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${data.aws_region.current.region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true

  tags = merge(local.tags, { Name = "${var.name}-${each.value}" })
}

# ---------------------------------------------------------------------------
# Flow logs
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name              = "/aws/vpc/${var.name}/flow-logs"
  retention_in_days = var.flow_log_retention_days

  tags = merge(local.tags, { Name = "${var.name}-flow-logs" })
}

data "aws_iam_policy_document" "flow_logs_assume" {
  count = var.enable_flow_logs ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name               = "${var.name}-flow-logs"
  description        = "Allows VPC Flow Logs to write to CloudWatch Logs"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_assume[0].json

  tags = local.tags
}

data "aws_iam_policy_document" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    # Scoped to this log group. The AWS docs example uses "*", which grants
    # write access to every log group in the account.
    resources = ["${aws_cloudwatch_log_group.flow_logs[0].arn}:*"]
  }
}

resource "aws_iam_role_policy" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name   = "write-flow-logs"
  role   = aws_iam_role.flow_logs[0].id
  policy = data.aws_iam_policy_document.flow_logs[0].json
}

resource "aws_flow_log" "this" {
  count = var.enable_flow_logs ? 1 : 0

  vpc_id                   = aws_vpc.this.id
  traffic_type             = var.flow_log_traffic_type
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.flow_logs[0].arn
  iam_role_arn             = aws_iam_role.flow_logs[0].arn
  max_aggregation_interval = 60

  tags = merge(local.tags, { Name = "${var.name}-flow-logs" })
}
