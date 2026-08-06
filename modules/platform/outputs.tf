output "url" {
  description = "Base URL for the service."
  value       = module.alb.url
}

output "alb_dns_name" {
  description = "Load balancer DNS name. Point a Route 53 alias at this."
  value       = module.alb.alb_dns_name
}

output "alb_zone_id" {
  description = "Load balancer hosted zone id, required for an alias record."
  value       = module.alb.alb_zone_id
}

output "vpc_id" {
  description = "VPC id."
  value       = module.vpc.vpc_id
}

output "private_subnet_ids" {
  description = "Private subnet ids."
  value       = module.vpc.private_subnet_ids
}

output "nat_public_ips" {
  description = "Egress IPs. These are what a third party allowlists for this environment."
  value       = module.vpc.nat_public_ips
}

output "autoscaling_group_name" {
  description = "Auto Scaling group name."
  value       = module.compute.autoscaling_group_name
}

output "instance_role_name" {
  description = "Instance IAM role, for attaching application-specific policies."
  value       = module.compute.instance_role_name
}

output "database_endpoint" {
  description = "RDS endpoint, host:port."
  value       = module.database.endpoint
}

output "database_secret_arn" {
  description = "Secrets Manager ARN holding the database credentials."
  value       = module.database.secret_arn
}

output "artifacts_bucket" {
  description = "Artifacts bucket name."
  value       = module.storage.artifacts_bucket_name
}

output "logs_bucket" {
  description = "Access log bucket name."
  value       = module.storage.logs_bucket_name
}

output "alarm_topic_arn" {
  description = "SNS topic alarms publish to. Subscribe PagerDuty here."
  value       = module.observability.sns_topic_arn
}

output "log_group_name" {
  description = "Application log group."
  value       = module.observability.log_group_name
}

output "dashboard_name" {
  description = "CloudWatch dashboard name."
  value       = module.observability.dashboard_name
}

output "alarm_names" {
  description = "Every alarm created, for runbook cross-reference."
  value       = module.observability.alarm_names
}
