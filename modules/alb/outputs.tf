output "alb_arn" {
  description = "Load balancer ARN."
  value       = aws_lb.this.arn
}

output "alb_arn_suffix" {
  description = <<-EOT
    ARN suffix, in the form 'app/<name>/<id>'.

    This is what CloudWatch metrics are dimensioned by, not the full ARN. The
    observability module needs it to build alarms.
  EOT
  value       = aws_lb.this.arn_suffix
}

output "alb_dns_name" {
  description = "Load balancer DNS name. Point a Route 53 alias record at this."
  value       = aws_lb.this.dns_name
}

output "alb_zone_id" {
  description = "Hosted zone id of the load balancer, required for an alias record."
  value       = aws_lb.this.zone_id
}

output "target_group_arn" {
  description = "Target group ARN. The ASG attaches to this."
  value       = aws_lb_target_group.this.arn
}

output "target_group_arn_suffix" {
  description = "Target group ARN suffix, for CloudWatch metric dimensions."
  value       = aws_lb_target_group.this.arn_suffix
}

output "target_group_name" {
  description = "Generated target group name."
  value       = aws_lb_target_group.this.name
}

output "https_listener_arn" {
  description = "HTTPS listener ARN, if a certificate was supplied."
  value       = try(aws_lb_listener.https[0].arn, null)
}

output "http_listener_arn" {
  description = "HTTP listener ARN. Redirects to HTTPS when a certificate exists."
  value       = aws_lb_listener.http.arn
}

output "url" {
  description = "Base URL for the service."
  value       = local.has_certificate ? "https://${aws_lb.this.dns_name}" : "http://${aws_lb.this.dns_name}"
}
