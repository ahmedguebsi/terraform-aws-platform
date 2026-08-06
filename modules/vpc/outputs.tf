output "vpc_id" {
  description = "VPC id."
  value       = aws_vpc.this.id
}

output "vpc_arn" {
  description = "VPC ARN."
  value       = aws_vpc.this.arn
}

output "vpc_cidr_block" {
  description = "VPC CIDR. Useful for security group rules that need to allow the whole VPC."
  value       = aws_vpc.this.cidr_block
}

output "availability_zones" {
  description = "AZs this VPC spans, in the order subnets were created."
  value       = local.azs
}

output "public_subnet_ids" {
  description = "Public subnet ids, for internet-facing load balancers."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "Private subnet ids, for application instances."
  value       = aws_subnet.private[*].id
}

output "database_subnet_ids" {
  description = "Database subnet ids. These have no route off the VPC."
  value       = aws_subnet.database[*].id
}

output "public_subnet_cidrs" {
  description = "Public subnet CIDRs."
  value       = local.public_subnet_cidrs
}

output "private_subnet_cidrs" {
  description = "Private subnet CIDRs."
  value       = local.private_subnet_cidrs
}

output "database_subnet_cidrs" {
  description = "Database subnet CIDRs."
  value       = local.database_subnet_cidrs
}

output "db_subnet_group_name" {
  description = "RDS subnet group name, consumed by the database module."
  value       = aws_db_subnet_group.this.name
}

output "internet_gateway_id" {
  description = "Internet gateway id."
  value       = aws_internet_gateway.this.id
}

output "nat_gateway_ids" {
  description = "NAT gateway ids. One element when single_nat_gateway is true, otherwise one per AZ."
  value       = aws_nat_gateway.this[*].id
}

output "nat_public_ips" {
  description = <<-EOT
    Public IPs of the NAT gateways.

    These are the source addresses all private-subnet egress appears to come
    from, so they are what a third party allowlists to permit traffic from this
    environment.
  EOT
  value       = aws_eip.nat[*].public_ip
}

output "private_route_table_ids" {
  description = "Private route table ids, one per AZ."
  value       = aws_route_table.private[*].id
}

output "database_route_table_id" {
  description = "Database route table id. Intentionally has no default route."
  value       = aws_route_table.database.id
}

output "default_security_group_id" {
  description = "Default security group. All rules are revoked; do not attach anything to it."
  value       = aws_default_security_group.this.id
}

output "s3_vpc_endpoint_id" {
  description = "S3 gateway endpoint id, if enabled."
  value       = try(aws_vpc_endpoint.s3[0].id, null)
}

output "interface_endpoint_ids" {
  description = "Interface VPC endpoint ids by service name, if enabled."
  value       = { for name, ep in aws_vpc_endpoint.interface : name => ep.id }
}

output "flow_log_group_name" {
  description = "CloudWatch log group receiving VPC flow logs, if enabled."
  value       = try(aws_cloudwatch_log_group.flow_logs[0].name, null)
}
