# CloudWatch logs, alarms, dashboard and the SNS topic alarms publish to.
#
# Every alarm here sets `treat_missing_data`. The default is "missing", which
# means an alarm whose metric stops reporting entirely goes to INSUFFICIENT_DATA
# rather than ALARM -- so the most severe failure (the thing died and stopped
# emitting metrics) is the one that does not page anyone. Each alarm below
# chooses explicitly, and says why.

data "aws_region" "current" {}

locals {
  tags = merge({ Module = "observability" }, var.tags)

  # Driven by explicit booleans, never by whether an ARN is null. See the
  # comment above these variables: an ARN arriving from another module is
  # unknown at plan time, and a `count` that depends on it fails the plan.
  has_alb      = var.enable_alb_alarms
  has_targets  = var.enable_alb_alarms
  has_asg      = var.enable_compute_alarms
  has_database = var.enable_database_alarms
}

# NOTE: "alarm group enabled without its ARN" is guarded by variable validation
# on each ARN variable rather than a precondition here. Variable validation runs
# before any resource is evaluated, so the operator gets a clear message instead
# of an alarm built with a null dimension.

# ---------------------------------------------------------------------------
# Notification topic
# ---------------------------------------------------------------------------
resource "aws_sns_topic" "alarms" {
  name = "${var.name}-alarms"
  # SNS supports server-side encryption with a KMS key; alias/aws/sns is the
  # AWS-managed one and costs nothing.
  kms_master_key_id = "alias/aws/sns"

  tags = merge(local.tags, { Name = "${var.name}-alarms" })
}

# Only CloudWatch may publish. Without a topic policy, any principal in the
# account can publish to it, which means anyone can forge an alarm notification.
data "aws_iam_policy_document" "alarms" {
  statement {
    sid    = "AllowCloudWatchAlarmsToPublish"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alarms.arn]
  }
}

resource "aws_sns_topic_policy" "alarms" {
  arn    = aws_sns_topic.alarms.arn
  policy = data.aws_iam_policy_document.alarms.json
}

resource "aws_sns_topic_subscription" "email" {
  for_each = toset(var.alarm_email_addresses)

  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "email"
  endpoint  = each.value

  # Email subscriptions require the recipient to click a confirmation link.
  # Terraform cannot do that, so the subscription shows as pending until
  # someone does -- and a pending subscription receives nothing.
  lifecycle {
    ignore_changes = [confirmation_timeout_in_minutes]
  }
}

# ---------------------------------------------------------------------------
# Application log group
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "app" {
  name = "/aws/${var.name}/application"
  # CloudWatch Logs defaults to never expire. That default is the single most
  # common cause of a surprise CloudWatch bill.
  retention_in_days = var.log_retention_days

  tags = merge(local.tags, { Name = "${var.name}-application" })
}

# Turn a log pattern into a metric so it can be alarmed on. Counting ERROR lines
# catches application failures that never reach the load balancer as a 5xx --
# background jobs, consumers, anything off the request path.
resource "aws_cloudwatch_log_metric_filter" "errors" {
  name           = "${var.name}-error-count"
  log_group_name = aws_cloudwatch_log_group.app.name
  # Matches the structured JSON these services emit.
  pattern = "{ $.level = \"ERROR\" }"

  metric_transformation {
    name      = "ApplicationErrors"
    namespace = var.name
    value     = "1"
    # Without this the metric reports nothing when there are no errors, and
    # `treat_missing_data` has to compensate. Emitting an explicit 0 makes the
    # metric continuous and the alarm honest.
    default_value = 0
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "application_errors" {
  alarm_name        = "${var.name}-application-errors"
  alarm_description = "Application is logging ERROR-level messages. Check the application log group."

  namespace           = var.name
  metric_name         = "ApplicationErrors"
  statistic           = "Sum"
  period              = var.alarm_period_seconds
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"

  # The filter emits 0 when there are no errors, so missing data genuinely means
  # "no logs at all" -- which for a service under load is itself suspicious, but
  # not something to page on. notBreaching is right here.
  treat_missing_data = "notBreaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Load balancer alarms
# ---------------------------------------------------------------------------
# Errors the LOAD BALANCER generated: no healthy target, or it could not reach
# one. Distinct from application 5xx below, and usually more urgent -- this
# means requests are failing before they even arrive.
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  count = local.has_alb ? 1 : 0

  alarm_name        = "${var.name}-alb-5xx"
  alarm_description = "The load balancer itself is returning 5xx: no healthy targets, or it cannot reach them."

  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_ELB_5XX_Count"
  statistic           = "Sum"
  period              = var.alarm_period_seconds
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = var.alb_5xx_threshold
  comparison_operator = "GreaterThanThreshold"

  dimensions = { LoadBalancer = var.alb_arn_suffix }

  # AWS does not emit this metric when the count is zero, so missing data means
  # "no errors".
  treat_missing_data = "notBreaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

# Errors the APPLICATION returned. A code problem, not an infrastructure one.
resource "aws_cloudwatch_metric_alarm" "target_5xx" {
  count = local.has_alb && local.has_targets ? 1 : 0

  alarm_name        = "${var.name}-target-5xx"
  alarm_description = "Application instances are returning 5xx. This is a code or dependency problem, not a load balancer one."

  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  statistic           = "Sum"
  period              = var.alarm_period_seconds
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = var.target_5xx_threshold
  comparison_operator = "GreaterThanThreshold"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  treat_missing_data = "notBreaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "target_response_time" {
  count = local.has_alb && local.has_targets ? 1 : 0

  alarm_name        = "${var.name}-target-latency"
  alarm_description = "p99 response time is above target. Check queue depth and database latency before scaling."

  namespace   = "AWS/ApplicationELB"
  metric_name = "TargetResponseTime"
  # p99, not Average. An average hides exactly the tail that users experience as
  # "the site is slow", and a service can hold a healthy average while a tenth
  # of requests time out.
  extended_statistic  = "p99"
  period              = var.alarm_period_seconds
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = var.target_response_time_threshold
  comparison_operator = "GreaterThanThreshold"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  treat_missing_data = "notBreaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

# The one alarm that must treat missing data as BREACHING.
#
# If the target group stops reporting healthy host count, the most likely
# explanation is that there are no hosts at all. Treating that as "not
# breaching" means a total outage produces silence.
resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  count = local.has_alb && local.has_targets ? 1 : 0

  alarm_name        = "${var.name}-no-healthy-hosts"
  alarm_description = "The target group has no healthy hosts. The service is down."

  namespace           = "AWS/ApplicationELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"

  dimensions = {
    LoadBalancer = var.alb_arn_suffix
    TargetGroup  = var.target_group_arn_suffix
  }

  treat_missing_data = "breaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Compute alarms
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_metric_alarm" "asg_cpu" {
  count = local.has_asg ? 1 : 0

  alarm_name        = "${var.name}-asg-cpu"
  alarm_description = "Sustained high CPU across the Auto Scaling group. Check whether scaling is keeping up."

  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = var.alarm_period_seconds
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = var.cpu_threshold
  comparison_operator = "GreaterThanThreshold"

  dimensions = { AutoScalingGroupName = var.autoscaling_group_name }

  treat_missing_data = "notBreaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Database alarms
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_metric_alarm" "database_cpu" {
  count = local.has_database ? 1 : 0

  alarm_name        = "${var.name}-db-cpu"
  alarm_description = "RDS CPU is high. On a burstable class, check CPUCreditBalance before assuming a query problem."

  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = var.alarm_period_seconds
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = var.database_cpu_threshold
  comparison_operator = "GreaterThanThreshold"

  dimensions = { DBInstanceIdentifier = var.db_instance_id }

  # Missing RDS metrics means the instance is not reporting, which is a
  # problem in itself.
  treat_missing_data = "breaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

# A database that fills its volume stops accepting writes. That is a hard
# outage, not a degradation, so this alarms with enough headroom to act.
resource "aws_cloudwatch_metric_alarm" "database_storage" {
  count = local.has_database ? 1 : 0

  alarm_name        = "${var.name}-db-storage"
  alarm_description = "RDS free storage is low. A full volume stops accepting writes entirely."

  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  statistic           = "Minimum"
  period              = var.alarm_period_seconds
  evaluation_periods  = 1
  threshold           = var.database_free_storage_threshold_bytes
  comparison_operator = "LessThanThreshold"

  dimensions = { DBInstanceIdentifier = var.db_instance_id }

  treat_missing_data = "breaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "database_connections" {
  count = local.has_database ? 1 : 0

  alarm_name        = "${var.name}-db-connections"
  alarm_description = "RDS connection count is high. Check for a connection leak or a missing pool."

  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  statistic           = "Average"
  period              = var.alarm_period_seconds
  evaluation_periods  = var.alarm_evaluation_periods
  threshold           = var.database_connection_threshold
  comparison_operator = "GreaterThanThreshold"

  dimensions = { DBInstanceIdentifier = var.db_instance_id }

  treat_missing_data = "notBreaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Dashboard
# ---------------------------------------------------------------------------
# Widget groups are assembled with slice() rather than a `cond ? [...] : []`
# conditional. HCL compares tuple types element-wise, so a 3-element tuple and
# an empty one are different types and the conditional fails to typecheck.
# slice() always returns the same tuple type, just shorter -- taking 0 elements
# is how you express "omit this group".
locals {
  alb_widgets = [
    {
      type = "metric", x = 0, y = 0, width = 12, height = 6
      properties = {
        title  = "Requests and errors"
        region = data.aws_region.current.region
        view   = "timeSeries"
        metrics = [
          ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix, { stat = "Sum", label = "Requests" }],
          [".", "HTTPCode_ELB_5XX_Count", ".", ".", { stat = "Sum", label = "ELB 5xx" }],
          [".", "HTTPCode_Target_5XX_Count", ".", ".", { stat = "Sum", label = "Target 5xx" }],
        ]
      }
    },
    {
      type = "metric", x = 12, y = 0, width = 12, height = 6
      properties = {
        title  = "Latency"
        region = data.aws_region.current.region
        view   = "timeSeries"
        metrics = [
          ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p50", label = "p50" }],
          ["...", { stat = "p95", label = "p95" }],
          ["...", { stat = "p99", label = "p99" }],
        ]
      }
    },
    {
      type = "metric", x = 0, y = 6, width = 12, height = 6
      properties = {
        title  = "Healthy hosts"
        region = data.aws_region.current.region
        view   = "timeSeries"
        metrics = [
          ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.target_group_arn_suffix, { stat = "Minimum" }],
          [".", "UnHealthyHostCount", ".", ".", ".", ".", { stat = "Maximum" }],
        ]
      }
    },
  ]

  asg_widgets = [
    {
      type = "metric", x = 12, y = 6, width = 12, height = 6
      properties = {
        title  = "Compute"
        region = data.aws_region.current.region
        view   = "timeSeries"
        metrics = [
          ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.autoscaling_group_name, { stat = "Average" }],
          ["AWS/AutoScaling", "GroupInServiceInstances", ".", ".", { stat = "Average" }],
        ]
      }
    },
  ]

  database_widgets = [
    {
      type = "metric", x = 0, y = 12, width = 24, height = 6
      properties = {
        title  = "Database"
        region = data.aws_region.current.region
        view   = "timeSeries"
        metrics = [
          ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", var.db_instance_id, { stat = "Average" }],
          [".", "DatabaseConnections", ".", ".", { stat = "Average" }],
          [".", "FreeStorageSpace", ".", ".", { stat = "Minimum", yAxis = "right" }],
          [".", "ReadLatency", ".", ".", { stat = "Average" }],
          [".", "WriteLatency", ".", ".", { stat = "Average" }],
        ]
      }
    },
  ]

  # Laid out to be read top-to-bottom during an incident: traffic and errors
  # first (is it broken), then latency (how badly), then capacity (why).
  dashboard_widgets = concat(
    slice(local.alb_widgets, 0, local.has_alb && local.has_targets ? length(local.alb_widgets) : 0),
    slice(local.asg_widgets, 0, local.has_asg ? length(local.asg_widgets) : 0),
    slice(local.database_widgets, 0, local.has_database ? length(local.database_widgets) : 0),
  )
}

resource "aws_cloudwatch_dashboard" "this" {
  count = var.create_dashboard ? 1 : 0

  dashboard_name = var.name
  dashboard_body = jsonencode({ widgets = local.dashboard_widgets })
}
