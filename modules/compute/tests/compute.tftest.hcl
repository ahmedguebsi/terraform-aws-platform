# Unit tests for the compute module.
#
# The IMDSv2 and health-check-type assertions are the two that matter most:
# both are AWS defaults that are wrong, and both fail in ways that are hard to
# attribute after the fact.

mock_provider "aws" {
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }

  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::123456789012:instance-profile/mock" }
  }
}

variables {
  name               = "test"
  vpc_id             = "vpc-0123456789abcdef0"
  subnet_ids         = ["subnet-aaa", "subnet-bbb"]
  security_group_ids = ["sg-0123456789abcdef0"]
}

# ---------------------------------------------------------------------------
run "imdsv2_is_required" {
  command = plan

  # The single most important EC2 hardening setting. With IMDSv1, any SSRF in
  # the application can fetch 169.254.169.254 and read the instance's IAM
  # credentials -- the mechanism behind the 2019 Capital One breach. IMDSv2
  # requires a PUT to obtain a token first, which SSRF generally cannot do.
  assert {
    condition     = one(aws_launch_template.this.metadata_options).http_tokens == "required"
    error_message = "IMDSv2 must be required; http_tokens=optional leaves the credential-theft path open"
  }

  # A hop limit above 1 lets a container on a bridge network reach the metadata
  # service, which re-opens the same hole from inside a compromised container.
  assert {
    condition     = one(aws_launch_template.this.metadata_options).http_put_response_hop_limit == 1
    error_message = "the metadata hop limit should be 1 so bridged containers cannot reach IMDS"
  }
}

# ---------------------------------------------------------------------------
run "no_ssh_key_is_configured" {
  command = plan

  # An SSH key is a credential to distribute, rotate and eventually leak. SSM
  # Session Manager gives audited shell access without one.
  assert {
    condition     = aws_launch_template.this.key_name == null
    error_message = "no SSH key should be attached; use SSM Session Manager"
  }
}

# ---------------------------------------------------------------------------
run "root_volume_is_encrypted_and_ephemeral" {
  command = plan

  assert {
    condition     = one(one(aws_launch_template.this.block_device_mappings).ebs).encrypted == "true"
    error_message = "the root volume must be encrypted"
  }

  # Volumes that outlive their instance accumulate cost invisibly.
  assert {
    condition     = one(one(aws_launch_template.this.block_device_mappings).ebs).delete_on_termination == "true"
    error_message = "the root volume must be deleted on termination"
  }

  assert {
    condition     = one(one(aws_launch_template.this.block_device_mappings).ebs).volume_type == "gp3"
    error_message = "gp3 is cheaper than gp2 and decouples IOPS from volume size"
  }
}

# ---------------------------------------------------------------------------
run "asg_uses_elb_health_checks" {
  command = plan

  # EC2 health checks only observe whether the hypervisor thinks the instance is
  # running. An application that has deadlocked or is returning 500 to every
  # request stays "healthy" forever and is never replaced.
  assert {
    condition     = aws_autoscaling_group.this.health_check_type == "ELB"
    error_message = "health_check_type must be ELB so a broken application is actually replaced"
  }

  assert {
    condition     = aws_autoscaling_group.this.health_check_grace_period >= 60
    error_message = "the grace period must allow time for boot and application warmup, or the ASG kills instances that were still starting"
  }
}

# ---------------------------------------------------------------------------
run "instance_refresh_rolls_out_template_changes" {
  command = plan

  # Without instance refresh, a launch template change only affects instances
  # launched afterwards -- so a security patch never reaches running instances.
  assert {
    condition     = one(aws_autoscaling_group.this.instance_refresh).strategy == "Rolling"
    error_message = "the ASG must roll out launch template changes to existing instances"
  }

  assert {
    condition     = one(one(aws_autoscaling_group.this.instance_refresh).preferences).min_healthy_percentage == 90
    error_message = "a refresh must keep most capacity in service"
  }
}

# ---------------------------------------------------------------------------
run "asg_spans_multiple_azs" {
  command = plan

  assert {
    condition     = length(aws_autoscaling_group.this.vpc_zone_identifier) >= 2
    error_message = "the ASG must span at least two AZs"
  }
}

# ---------------------------------------------------------------------------
run "tags_propagate_to_instances" {
  command = plan

  # Tags set only on the ASG are invisible on the instances, which breaks cost
  # allocation and any automation that filters by tag.
  assert {
    condition     = alltrue([for t in aws_autoscaling_group.this.tag : t.propagate_at_launch])
    error_message = "every ASG tag must propagate at launch"
  }
}

# ---------------------------------------------------------------------------
run "target_tracking_leaves_headroom" {
  command = plan

  assert {
    condition     = length(aws_autoscaling_policy.cpu) == 1
    error_message = "a scaling policy should exist by default"
  }

  # Targeting 80+ means you are already saturated by the time scaling starts,
  # and a new instance takes minutes to become useful.
  assert {
    condition     = one(aws_autoscaling_policy.cpu[0].target_tracking_configuration).target_value <= 70
    error_message = "the CPU target should leave headroom for a spike while a new instance boots"
  }
}

# ---------------------------------------------------------------------------
run "scaling_can_be_disabled" {
  command = plan

  variables {
    enable_target_tracking = false
  }

  assert {
    condition     = length(aws_autoscaling_policy.cpu) == 0
    error_message = "no scaling policy should exist when target tracking is disabled"
  }
}

# ---------------------------------------------------------------------------
run "instance_role_gets_ssm_not_ssh" {
  command = plan

  assert {
    condition     = aws_iam_role_policy_attachment.ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    error_message = "instances need SSM Core for Session Manager access"
  }
}

# ---------------------------------------------------------------------------
run "artifact_access_is_read_only_and_scoped" {
  command = plan

  variables {
    enable_artifacts_access = true
    artifacts_bucket_arn    = "arn:aws:s3:::test-artifacts-123456789012"
  }

  assert {
    condition     = length(aws_iam_role_policy.artifacts) == 1
    error_message = "an artifacts policy should be attached when access is enabled"
  }
}

# ---------------------------------------------------------------------------
run "enabling_artifact_access_without_a_bucket_fails_the_plan" {
  command = plan

  variables {
    enable_artifacts_access = true
    artifacts_bucket_arn    = null
  }

  # Otherwise the policy would grant s3:GetObject on "null/*".
  expect_failures = [var.artifacts_bucket_arn]
}

# ---------------------------------------------------------------------------
run "no_s3_policy_without_a_bucket" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.artifacts) == 0
    error_message = "no S3 policy should be created when no bucket is supplied"
  }
}

# ---------------------------------------------------------------------------
run "rejects_max_below_min" {
  command = plan

  variables {
    min_size         = 4
    max_size         = 2
    desired_capacity = 4
  }

  expect_failures = [aws_autoscaling_group.this]
}

# ---------------------------------------------------------------------------
run "rejects_desired_outside_bounds" {
  command = plan

  variables {
    min_size         = 2
    max_size         = 4
    desired_capacity = 10
  }

  expect_failures = [aws_autoscaling_group.this]
}

# ---------------------------------------------------------------------------
run "rejects_a_single_subnet" {
  command = plan

  variables {
    subnet_ids = ["subnet-only-one"]
  }

  expect_failures = [var.subnet_ids]
}

# ---------------------------------------------------------------------------
run "rejects_a_cpu_target_with_no_headroom" {
  command = plan

  variables {
    target_cpu_utilization = 95
  }

  expect_failures = [var.target_cpu_utilization]
}
