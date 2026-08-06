output "sns_topic_arn" {
  description = "Alarm topic. Subscribe PagerDuty or Opsgenie to this."
  value       = aws_sns_topic.alarms.arn
}

output "sns_topic_name" {
  description = "Alarm topic name."
  value       = aws_sns_topic.alarms.name
}

output "log_group_name" {
  description = "Application log group. Point the CloudWatch agent at this."
  value       = aws_cloudwatch_log_group.app.name
}

output "log_group_arn" {
  description = "Application log group ARN, for IAM policies."
  value       = aws_cloudwatch_log_group.app.arn
}

output "dashboard_name" {
  description = "CloudWatch dashboard name, if one was created."
  value       = try(aws_cloudwatch_dashboard.this[0].dashboard_name, null)
}

output "alarm_names" {
  description = "Every alarm created, for reference in runbooks."
  value = compact([
    aws_cloudwatch_metric_alarm.application_errors.alarm_name,
    try(aws_cloudwatch_metric_alarm.alb_5xx[0].alarm_name, ""),
    try(aws_cloudwatch_metric_alarm.target_5xx[0].alarm_name, ""),
    try(aws_cloudwatch_metric_alarm.target_response_time[0].alarm_name, ""),
    try(aws_cloudwatch_metric_alarm.unhealthy_hosts[0].alarm_name, ""),
    try(aws_cloudwatch_metric_alarm.asg_cpu[0].alarm_name, ""),
    try(aws_cloudwatch_metric_alarm.database_cpu[0].alarm_name, ""),
    try(aws_cloudwatch_metric_alarm.database_storage[0].alarm_name, ""),
    try(aws_cloudwatch_metric_alarm.database_connections[0].alarm_name, ""),
  ])
}
