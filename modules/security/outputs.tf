output "alb_security_group_id" {
  description = "Security group for the application load balancer."
  value       = aws_security_group.alb.id
}

output "app_security_group_id" {
  description = "Security group for application instances."
  value       = aws_security_group.app.id
}

output "database_security_group_id" {
  description = "Security group for RDS."
  value       = aws_security_group.database.id
}

output "bastion_security_group_id" {
  description = "Security group for the bastion, if one was created."
  value       = try(aws_security_group.bastion[0].id, null)
}

output "app_port" {
  description = "Port the application listens on. Passed through so the ALB target group and the launch template cannot disagree."
  value       = var.app_port
}

output "database_port" {
  description = "Database port, passed through for the same reason."
  value       = var.database_port
}
