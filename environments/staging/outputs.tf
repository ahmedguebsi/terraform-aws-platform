output "url" {
  description = "Base URL for the service."
  value       = module.platform.url
}

output "alb_dns_name" {
  description = "Load balancer DNS name."
  value       = module.platform.alb_dns_name
}

output "vpc_id" {
  description = "VPC id."
  value       = module.platform.vpc_id
}

output "nat_public_ips" {
  description = "Egress IPs to allowlist with third parties."
  value       = module.platform.nat_public_ips
}

output "database_endpoint" {
  description = "RDS endpoint."
  value       = module.platform.database_endpoint
}

output "database_secret_arn" {
  description = "Secrets Manager ARN with the database credentials."
  value       = module.platform.database_secret_arn
}

output "artifacts_bucket" {
  description = "Artifacts bucket."
  value       = module.platform.artifacts_bucket
}

output "alarm_topic_arn" {
  description = "SNS topic for alarms."
  value       = module.platform.alarm_topic_arn
}

output "dashboard_name" {
  description = "CloudWatch dashboard."
  value       = module.platform.dashboard_name
}
