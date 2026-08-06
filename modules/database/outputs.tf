output "db_instance_id" {
  description = "RDS instance identifier, needed for CloudWatch alarm dimensions."
  value       = aws_db_instance.this.id
}

output "db_instance_arn" {
  description = "RDS instance ARN."
  value       = aws_db_instance.this.arn
}

output "endpoint" {
  description = "Connection endpoint, in host:port form."
  value       = aws_db_instance.this.endpoint
}

output "address" {
  description = "Hostname only, without the port."
  value       = aws_db_instance.this.address
}

output "port" {
  description = "Database port."
  value       = aws_db_instance.this.port
}

output "database_name" {
  description = "Initial database name."
  value       = aws_db_instance.this.db_name
}

output "master_username" {
  description = "Master username."
  value       = aws_db_instance.this.username
}

output "secret_arn" {
  description = <<-EOT
    Secrets Manager ARN holding the master credentials.

    Grant the application role secretsmanager:GetSecretValue on this rather than
    passing a password through environment variables or user data.
  EOT
  value       = aws_secretsmanager_secret.master.arn
}

output "secret_name" {
  description = "Secrets Manager secret name."
  value       = aws_secretsmanager_secret.master.name
}

output "parameter_group_name" {
  description = "Parameter group applied to the instance."
  value       = aws_db_parameter_group.this.name
}

# The password itself is deliberately NOT an output.
#
# A sensitive output is still written to state and is retrievable with
# `terraform output -raw`, which invites it into shell history and CI logs.
# Consumers read Secrets Manager instead; that is what secret_arn is for.
