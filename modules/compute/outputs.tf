output "autoscaling_group_name" {
  description = "Auto Scaling group name, needed for CloudWatch alarm dimensions."
  value       = aws_autoscaling_group.this.name
}

output "autoscaling_group_arn" {
  description = "Auto Scaling group ARN."
  value       = aws_autoscaling_group.this.arn
}

output "subnet_ids" {
  description = <<-EOT
    Subnets the Auto Scaling group launches into.

    Echoes the input deliberately. "Which subnets is this ASG actually in" is
    both a question you ask while debugging connectivity and the one piece of
    wiring a composition test cannot otherwise observe -- a caller that passed
    public subnets by mistake would put every instance directly on the internet,
    and nothing inside this module could detect it.
  EOT
  value       = aws_autoscaling_group.this.vpc_zone_identifier
}

output "launch_template_id" {
  description = "Launch template id."
  value       = aws_launch_template.this.id
}

output "launch_template_latest_version" {
  description = "Latest launch template version."
  value       = aws_launch_template.this.latest_version
}

output "instance_role_arn" {
  description = "IAM role ARN assumed by the instances."
  value       = aws_iam_role.instance.arn
}

output "instance_role_name" {
  description = "IAM role name, for attaching additional policies from the caller."
  value       = aws_iam_role.instance.name
}

output "instance_profile_arn" {
  description = "Instance profile ARN."
  value       = aws_iam_instance_profile.this.arn
}

output "ami_id" {
  description = "AMI resolved from SSM. Changes when AWS publishes a patched Amazon Linux 2023 image."
  value       = local.ami_id
}

output "scaling_policy_arn" {
  description = "CPU target-tracking policy ARN, if enabled."
  value       = try(aws_autoscaling_policy.cpu[0].arn, null)
}
