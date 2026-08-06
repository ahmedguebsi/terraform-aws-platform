# Unit tests for the ALB module.

mock_provider "aws" {}

variables {
  name               = "test"
  vpc_id             = "vpc-0123456789abcdef0"
  subnet_ids         = ["subnet-aaa", "subnet-bbb", "subnet-ccc"]
  security_group_ids = ["sg-0123456789abcdef0"]
}

# ---------------------------------------------------------------------------
run "request_smuggling_protection_is_on" {
  command = plan

  # AWS defaults this OFF for backwards compatibility. Leaving it off allows a
  # crafted header set to be parsed one way by the ALB and another by the
  # backend, which is HTTP request smuggling.
  assert {
    condition     = aws_lb.this.drop_invalid_header_fields
    error_message = "drop_invalid_header_fields must be enabled"
  }
}

# ---------------------------------------------------------------------------
run "health_check_targets_readiness_not_liveness" {
  command = plan

  # A liveness endpoint returns 200 while the app is still warming up, so the
  # ALB would route traffic to an instance that cannot serve it.
  assert {
    condition     = one(aws_lb_target_group.this.health_check).path == "/ready"
    error_message = "the default health check should probe a readiness endpoint"
  }

  assert {
    condition     = one(aws_lb_target_group.this.health_check).matcher == "200"
    error_message = "only a 200 should count as healthy"
  }
}

# ---------------------------------------------------------------------------
run "health_check_timeout_must_fit_inside_the_interval" {
  command = plan

  variables {
    health_check_interval = 5
    health_check_timeout  = 10
  }

  # Overlapping checks mark a merely-slow target unhealthy based on a check that
  # had not finished. Caught by a precondition rather than at apply time.
  expect_failures = [aws_lb_target_group.this]
}

# ---------------------------------------------------------------------------
run "no_certificate_serves_http_directly" {
  command = plan

  assert {
    condition     = length(aws_lb_listener.https) == 0
    error_message = "no HTTPS listener should exist without a certificate"
  }

  assert {
    condition     = one(aws_lb_listener.http.default_action).type == "forward"
    error_message = "without a certificate the HTTP listener must forward, since there is nowhere to redirect to"
  }
}

# ---------------------------------------------------------------------------
run "certificate_creates_https_and_redirects_http" {
  command = plan

  variables {
    certificate_arn = "arn:aws:acm:eu-west-1:123456789012:certificate/abcd-1234"
  }

  assert {
    condition     = length(aws_lb_listener.https) == 1
    error_message = "a certificate should produce an HTTPS listener"
  }

  assert {
    condition     = one(aws_lb_listener.http.default_action).type == "redirect"
    error_message = "with a certificate the HTTP listener must redirect, not serve"
  }

  # 301, not 302: a permanent redirect is cached, so returning clients never
  # send a plaintext request carrying a session cookie.
  assert {
    condition     = one(one(aws_lb_listener.http.default_action).redirect).status_code == "HTTP_301"
    error_message = "the HTTP to HTTPS redirect should be a permanent 301"
  }
}

# ---------------------------------------------------------------------------
run "enforce_https_without_a_certificate_fails_the_plan" {
  command = plan

  variables {
    enforce_https   = true
    certificate_arn = null
  }

  # Better a failed plan than a production environment quietly serving
  # plaintext because someone forgot to pass a certificate ARN.
  expect_failures = [terraform_data.https_guard]
}

# ---------------------------------------------------------------------------
run "tls_policy_is_modern" {
  command = plan

  variables {
    certificate_arn = "arn:aws:acm:eu-west-1:123456789012:certificate/abcd-1234"
  }

  assert {
    condition     = aws_lb_listener.https[0].ssl_policy == "ELBSecurityPolicy-TLS13-1-2-2021-06"
    error_message = "the default TLS policy should negotiate 1.3 and floor at 1.2"
  }
}

# ---------------------------------------------------------------------------
run "rejects_a_legacy_tls_policy" {
  command = plan

  variables {
    ssl_policy = "ELBSecurityPolicy-TLS-1-0-2015-04"
  }

  # TLS 1.0/1.1 fails PCI DSS and essentially every vendor security review.
  expect_failures = [var.ssl_policy]
}

# ---------------------------------------------------------------------------
run "idle_timeout_leaves_headroom_under_backend_keepalive" {
  command = plan

  # The ALB must give up on an idle connection BEFORE the backend does. If the
  # backend closes first, the next request over that connection fails and the
  # client sees an intermittent 502 with no matching application log.
  # The platform's inference service uses a 65s keep-alive.
  assert {
    condition     = aws_lb.this.idle_timeout < 65
    error_message = "idle_timeout must be below the backend keep-alive timeout (65s) or clients see intermittent 502s"
  }
}

# ---------------------------------------------------------------------------
run "access_logs_are_wired_when_a_bucket_is_supplied" {
  command = plan

  variables {
    access_logs_bucket = "test-logs-123456789012"
  }

  assert {
    condition     = one(aws_lb.this.access_logs).enabled
    error_message = "access logs should be enabled when a bucket is supplied"
  }

  # The prefix must match what the bucket policy grants PutObject on, or
  # delivery fails silently.
  assert {
    condition     = one(aws_lb.this.access_logs).prefix == "alb"
    error_message = "the access log prefix must match the storage module's alb_log_prefix output"
  }
}

# ---------------------------------------------------------------------------
run "access_logs_are_absent_without_a_bucket" {
  command = plan

  assert {
    condition     = length(aws_lb.this.access_logs) == 0
    error_message = "no access log block should be emitted without a bucket"
  }
}

# ---------------------------------------------------------------------------
run "target_group_uses_a_name_prefix_for_safe_replacement" {
  command = plan

  # Several target group attributes force replacement. With a fixed name the
  # replacement cannot be created while the old one holds the name, and the old
  # one cannot be deleted while a listener references it -- a deadlock.
  assert {
    condition     = aws_lb_target_group.this.name_prefix == "tg-"
    error_message = "the target group should use name_prefix with create_before_destroy"
  }
}

# ---------------------------------------------------------------------------
run "stickiness_is_disabled" {
  command = plan

  assert {
    condition     = one(aws_lb_target_group.this.stickiness).enabled == false
    error_message = "sticky sessions defeat even load distribution and hide state that should not be on the instance"
  }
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
run "rejects_a_name_that_would_exceed_the_aws_limit" {
  command = plan

  variables {
    name = "a-very-long-environment-name-indeed"
  }

  expect_failures = [var.name]
}

# ---------------------------------------------------------------------------
run "deletion_protection_is_configurable" {
  command = plan

  variables {
    enable_deletion_protection = true
  }

  assert {
    condition     = aws_lb.this.enable_deletion_protection
    error_message = "production environments must be able to enable deletion protection"
  }
}
