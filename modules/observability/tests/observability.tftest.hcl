# Unit tests for the observability module.
#
# The treat_missing_data assertions are the point of this file. CloudWatch's
# default is "missing", which sends an alarm to INSUFFICIENT_DATA rather than
# ALARM when the metric stops arriving -- so the worst failure (it died and
# stopped emitting) is the one that pages nobody.

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }

  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  # Under `command = apply`, mocked resources get random strings for computed
  # attributes. CloudWatch alarms validate that alarm_actions/ok_actions are
  # real ARNs, so the topic needs a well-formed one.
  mock_resource "aws_sns_topic" {
    defaults = {
      arn = "arn:aws:sns:eu-west-1:123456789012:mock-alarms"
    }
  }
}

variables {
  name        = "test"
  environment = "test"
}

# ---------------------------------------------------------------------------
run "log_retention_is_always_bounded" {
  command = plan

  # CloudWatch Logs defaults to never expire. That default is the single most
  # common cause of a surprise CloudWatch bill.
  assert {
    condition     = aws_cloudwatch_log_group.app.retention_in_days > 0
    error_message = "log retention must be set; never-expire grows cost without limit"
  }
}

# ---------------------------------------------------------------------------
run "rejects_a_retention_cloudwatch_will_not_accept" {
  command = plan

  variables {
    log_retention_days = 45
  }

  # CloudWatch only accepts specific retention values. Catching it in validation
  # beats a failed apply.
  expect_failures = [var.log_retention_days]
}

# ---------------------------------------------------------------------------
run "no_healthy_hosts_alarm_treats_missing_data_as_breaching" {
  command = plan

  variables {
    enable_alb_alarms       = true
    alb_arn_suffix          = "app/test-alb/0123456789abcdef"
    target_group_arn_suffix = "targetgroup/tg-abc/0123456789abcdef"
  }

  # THE most important assertion in this module. If the target group stops
  # reporting healthy host count, the likeliest explanation is that there are no
  # hosts. Treating that as notBreaching means a total outage produces silence.
  assert {
    condition     = aws_cloudwatch_metric_alarm.unhealthy_hosts[0].treat_missing_data == "breaching"
    error_message = "a missing HealthyHostCount metric almost certainly means zero hosts and must alarm"
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.unhealthy_hosts[0].comparison_operator == "LessThanThreshold"
    error_message = "the alarm must fire when healthy hosts fall BELOW the threshold"
  }
}

# ---------------------------------------------------------------------------
run "database_alarms_treat_missing_data_as_breaching" {
  command = plan

  variables {
    enable_database_alarms = true
    db_instance_id         = "test-db"
  }

  # RDS emits metrics continuously. Silence means the instance is not
  # reporting, which is itself the problem.
  assert {
    condition     = aws_cloudwatch_metric_alarm.database_cpu[0].treat_missing_data == "breaching"
    error_message = "missing RDS metrics mean the instance is not reporting"
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.database_storage[0].treat_missing_data == "breaching"
    error_message = "missing storage metrics must alarm"
  }
}

# ---------------------------------------------------------------------------
run "storage_alarm_fires_on_a_single_period" {
  command = plan

  variables {
    enable_database_alarms = true
    db_instance_id         = "test-db"
  }

  # A full volume stops accepting writes -- a hard outage. Waiting two periods
  # to confirm wastes the headroom the threshold was chosen to provide.
  assert {
    condition     = aws_cloudwatch_metric_alarm.database_storage[0].evaluation_periods == 1
    error_message = "low storage should alarm immediately, not after two periods"
  }
}

# ---------------------------------------------------------------------------
run "latency_alarms_on_p99_not_average" {
  command = plan

  variables {
    enable_alb_alarms       = true
    alb_arn_suffix          = "app/test-alb/0123456789abcdef"
    target_group_arn_suffix = "targetgroup/tg-abc/0123456789abcdef"
  }

  # An average hides the tail users actually experience. A service can hold a
  # healthy average while a tenth of requests time out.
  assert {
    condition     = aws_cloudwatch_metric_alarm.target_response_time[0].extended_statistic == "p99"
    error_message = "latency must alarm on a percentile, not an average"
  }
}

# ---------------------------------------------------------------------------
run "elb_and_target_errors_are_separate_alarms" {
  command = plan

  variables {
    enable_alb_alarms       = true
    alb_arn_suffix          = "app/test-alb/0123456789abcdef"
    target_group_arn_suffix = "targetgroup/tg-abc/0123456789abcdef"
  }

  # They mean different things: ELB 5xx is "no healthy target or cannot reach
  # one"; target 5xx is "the application returned an error". Different causes,
  # different responses, different people.
  assert {
    condition     = aws_cloudwatch_metric_alarm.alb_5xx[0].metric_name == "HTTPCode_ELB_5XX_Count"
    error_message = "the ELB alarm must watch ELB-generated 5xx"
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.target_5xx[0].metric_name == "HTTPCode_Target_5XX_Count"
    error_message = "the target alarm must watch application-returned 5xx"
  }
}

# ---------------------------------------------------------------------------
run "error_metric_filter_emits_zero_when_healthy" {
  command = plan

  # Without a default_value the metric reports nothing when there are no errors,
  # which forces treat_missing_data to compensate and makes the alarm ambiguous.
  assert {
    condition     = one(aws_cloudwatch_log_metric_filter.errors.metric_transformation).default_value == "0"
    error_message = "the error metric must emit 0 when healthy so the series is continuous"
  }
}

# ---------------------------------------------------------------------------
run "alarms_notify_on_recovery_too" {
  command = plan

  # Without ok_actions an incident channel fills with alarms and never shows
  # anything resolving, so nobody can tell current state from history.
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.application_errors.ok_actions) == 1
    error_message = "alarms must also notify when they recover"
  }
}

# ---------------------------------------------------------------------------
run "sns_topic_is_encrypted_and_restricted" {
  command = apply # the topic ARN is unknown until after apply

  assert {
    condition     = aws_sns_topic.alarms.kms_master_key_id == "alias/aws/sns"
    error_message = "the alarm topic should be encrypted"
  }

  # Without a topic policy, any principal in the account can publish and forge
  # an alarm notification.
  assert {
    condition     = aws_sns_topic_policy.alarms.arn == aws_sns_topic.alarms.arn
    error_message = "the topic must have a policy restricting who may publish"
  }
}

# ---------------------------------------------------------------------------
run "alarms_are_skipped_for_absent_targets" {
  command = plan

  # A module given no ALB should not create ALB alarms that would sit
  # permanently in INSUFFICIENT_DATA and train people to ignore the console.
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.alb_5xx) == 0
    error_message = "no ALB alarms should exist without an ALB"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.database_cpu) == 0
    error_message = "no database alarms should exist without a database"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.asg_cpu) == 0
    error_message = "no ASG alarms should exist without an ASG"
  }
}

# ---------------------------------------------------------------------------
run "full_stack_creates_the_expected_alarm_set" {
  command = apply

  variables {
    enable_alb_alarms       = true
    alb_arn_suffix          = "app/test-alb/0123456789abcdef"
    target_group_arn_suffix = "targetgroup/tg-abc/0123456789abcdef"
    enable_compute_alarms   = true
    autoscaling_group_name  = "test-asg"
    enable_database_alarms  = true
    db_instance_id          = "test-db"
  }

  assert {
    condition     = length(output.alarm_names) == 9
    error_message = "a fully wired platform should produce 9 alarms"
  }

  assert {
    condition     = output.dashboard_name == "test"
    error_message = "a dashboard should be created by default"
  }
}

# ---------------------------------------------------------------------------
run "dashboard_can_be_disabled" {
  command = plan

  variables {
    create_dashboard = false
  }

  assert {
    condition     = length(aws_cloudwatch_dashboard.this) == 0
    error_message = "the dashboard should be optional"
  }
}

# ---------------------------------------------------------------------------
run "email_subscriptions_are_created_per_address" {
  command = plan

  variables {
    alarm_email_addresses = ["ops@example.test", "oncall@example.test"]
  }

  assert {
    condition     = length(aws_sns_topic_subscription.email) == 2
    error_message = "expected one subscription per address"
  }
}
