# Launch template, Auto Scaling group and instance IAM role.
#
# Notable choices, each explained where it appears:
#
#   * IMDSv2 required -- the single most important EC2 hardening setting
#   * no SSH key, SSM instead
#   * launch template versioned, ASG uses instance refresh for rolling deploys
#   * ASG health check type ELB, not EC2

data "aws_ssm_parameter" "al2023_ami" {
  # Resolving the AMI from SSM rather than pinning an id means the launch
  # template always references the current patched Amazon Linux 2023 image, and
  # it works unchanged in every region. A hardcoded ami-* is region-specific and
  # goes stale the week after you write it.
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  # aws_ssm_parameter marks `value` sensitive because an SSM parameter CAN be a
  # SecureString. This particular one is a public, AWS-published AMI id and is
  # not a secret. Unwrapping it keeps the AMI visible in plan output, which
  # matters: "which AMI is this deploying?" is a question asked at every review,
  # and a redacted answer makes the plan less useful for no security benefit.
  ami_id = nonsensitive(data.aws_ssm_parameter.al2023_ami.value)

  tags = merge({ Module = "compute" }, var.tags)

  default_user_data = <<-BASH
    #!/bin/bash
    set -euo pipefail

    # Minimal bootstrap: the agents that make an instance operable, and nothing
    # else. A real deployment replaces this via var.user_data.
    dnf install -y amazon-cloudwatch-agent

    # SSM agent ships preinstalled on AL2023 but is not always enabled.
    systemctl enable --now amazon-ssm-agent

    cat > /opt/aws/amazon-cloudwatch-agent/etc/config.json <<'CWCONFIG'
    {
      "agent": { "metrics_collection_interval": 60 },
      "metrics": {
        "namespace": "${var.name}",
        "append_dimensions": {
          "AutoScalingGroupName": "$${aws:AutoScalingGroupName}",
          "InstanceId": "$${aws:InstanceId}"
        },
        "metrics_collected": {
          "mem": { "measurement": ["mem_used_percent"] },
          "disk": {
            "measurement": ["used_percent"],
            "resources": ["/"]
          }
        }
      }
    }
    CWCONFIG

    # Memory and disk are NOT reported by EC2 by default -- they are guest-level
    # metrics the hypervisor cannot see. Without this agent, "why did the
    # instance die" has no answer, because OOM is invisible in CloudWatch.
    /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
      -a fetch-config -m ec2 -s \
      -c file:/opt/aws/amazon-cloudwatch-agent/etc/config.json
  BASH
}

# ---------------------------------------------------------------------------
# Instance role
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = "${var.name}-instance"
  description        = "Role assumed by application instances"
  assume_role_policy = data.aws_iam_policy_document.assume.json

  tags = local.tags
}

# Session Manager. This is what replaces SSH: shell access with no inbound port,
# no key material to distribute or rotate, and every session recorded in
# CloudTrail. A bastion is strictly worse on all three counts.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "cloudwatch_agent" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

data "aws_iam_policy_document" "artifacts" {
  count = var.enable_artifacts_access ? 1 : 0

  statement {
    sid    = "ReadArtifacts"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
    ]
    resources = ["${var.artifacts_bucket_arn}/*"]
  }

  statement {
    sid       = "ListArtifacts"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [var.artifacts_bucket_arn]
  }
}

# Read only. Instances consume artifacts; they do not publish them. A build
# pipeline writes to this bucket with a different identity.
resource "aws_iam_role_policy" "artifacts" {
  count = var.enable_artifacts_access ? 1 : 0

  name   = "read-artifacts"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.artifacts[0].json
}

resource "aws_iam_instance_profile" "this" {
  name = "${var.name}-instance"
  role = aws_iam_role.instance.name

  tags = local.tags
}

# NOTE: the "artifact access enabled without a bucket" guard is a variable
# validation on artifacts_bucket_arn, not a precondition here. See that variable
# for why -- a precondition runs too late to beat the policy interpolation.

# ---------------------------------------------------------------------------
# Launch template
# ---------------------------------------------------------------------------
resource "aws_launch_template" "this" {
  name_prefix   = "${var.name}-"
  image_id      = local.ami_id
  instance_type = var.instance_type

  # No key_name. Deliberate: an SSH key on the instance is a credential to
  # distribute, rotate and eventually leak. SSM Session Manager provides audited
  # shell access without one.

  vpc_security_group_ids = var.security_group_ids

  iam_instance_profile {
    arn = aws_iam_instance_profile.this.arn
  }

  user_data = var.user_data != null ? var.user_data : base64encode(local.default_user_data)

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size = var.root_volume_size
      volume_type = var.root_volume_type
      encrypted   = true
      kms_key_id  = var.kms_key_arn
      # Without this the volume survives instance termination and accumulates
      # cost invisibly -- orphaned EBS volumes are a classic slow budget leak.
      delete_on_termination = true
    }
  }

  # IMDSv2 required. THE most important EC2 hardening setting.
  #
  # IMDSv1 answers an unauthenticated GET, so any server-side request forgery in
  # the application can read the instance's IAM credentials by fetching
  # 169.254.169.254. IMDSv2 requires a PUT to obtain a token first, which SSRF
  # generally cannot perform. This is the mechanism behind the 2019 Capital One
  # breach.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1 # 1 = the instance itself only, not containers on a bridge network
    instance_metadata_tags      = "enabled"
  }

  monitoring {
    enabled = var.enable_detailed_monitoring
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${var.name}-instance" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.tags, { Name = "${var.name}-root" })
  }

  # The ASG references a specific template version. Creating the new version
  # before destroying the old avoids a window where the ASG points at nothing.
  lifecycle {
    create_before_destroy = true
  }

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Auto Scaling group
# ---------------------------------------------------------------------------
resource "aws_autoscaling_group" "this" {
  name_prefix         = "${var.name}-"
  vpc_zone_identifier = var.subnet_ids

  min_size         = var.min_size
  max_size         = var.max_size
  desired_capacity = var.desired_capacity

  # ELB, not EC2.
  #
  # EC2 health checks only observe whether the hypervisor thinks the instance is
  # running -- an application that has deadlocked, run out of memory in its
  # container, or is returning 500 to every request stays "healthy" forever.
  # ELB health checks use the target group's readiness probe, so a broken
  # application is actually replaced.
  health_check_type         = "ELB"
  health_check_grace_period = var.health_check_grace_period

  target_group_arns = var.target_group_arns

  launch_template {
    id = aws_launch_template.this.id
    # Track the latest template version, so a template change is picked up by
    # the instance refresh below rather than requiring an ASG replacement.
    version = aws_launch_template.this.latest_version
  }

  # Rolling replacement when the launch template changes. Without this, updating
  # the template affects only instances launched afterwards, so a security patch
  # never reaches the instances already running.
  instance_refresh {
    strategy = "Rolling"

    preferences {
      min_healthy_percentage = var.instance_refresh_min_healthy_percentage
      # Wait for the readiness probe rather than assuming a fixed delay.
      instance_warmup = var.health_check_grace_period
    }

    triggers = ["tag"]
  }

  # Terminate the oldest launch template version first, so a refresh converges
  # rather than cycling instances at random.
  termination_policies = ["OldestLaunchTemplate", "OldestInstance"]

  # Wait for instances to pass ELB health checks before considering the ASG
  # created. Without this, a `terraform apply` returns green while the service
  # is still unable to serve traffic.
  wait_for_capacity_timeout = "10m"
  min_elb_capacity          = var.min_size

  dynamic "tag" {
    for_each = merge(local.tags, { Name = "${var.name}-instance" })

    content {
      key   = tag.key
      value = tag.value
      # Propagate so instances carry the tags cost allocation and automation
      # depend on. Tags set only on the ASG are invisible on the instances.
      propagate_at_launch = true
    }
  }

  lifecycle {
    create_before_destroy = true

    # desired_capacity drifts as scaling policies act. Without ignoring it,
    # every `terraform apply` would reset a scaled-out group back to its
    # configured starting size -- in the middle of the traffic that caused the
    # scale-out.
    ignore_changes = [desired_capacity]

    precondition {
      condition     = var.max_size >= var.min_size
      error_message = "max_size must be greater than or equal to min_size."
    }

    precondition {
      condition     = var.desired_capacity >= var.min_size && var.desired_capacity <= var.max_size
      error_message = "desired_capacity must be between min_size and max_size."
    }
  }
}

# ---------------------------------------------------------------------------
# Scaling
# ---------------------------------------------------------------------------
# Target tracking rather than step scaling. It computes the capacity needed to
# hold the target and manages its own alarms, where step scaling requires you to
# hand-tune thresholds and cooldowns that are wrong the moment traffic changes
# shape.
resource "aws_autoscaling_policy" "cpu" {
  count = var.enable_target_tracking ? 1 : 0

  name                   = "${var.name}-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.this.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }

    target_value = var.target_cpu_utilization
    # Scale-in is disabled deliberately in neither direction here; AWS applies a
    # conservative default that scales out fast and in slowly, which is the
    # behaviour you want.
  }
}
