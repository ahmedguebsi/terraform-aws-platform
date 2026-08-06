# Unit tests for the database module.
#
# Weighted toward the settings whose failure mode is data loss or exposure,
# because those are the ones you cannot fix after the fact.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }

  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock-rds-monitoring" }
  }
}

mock_provider "random" {}

variables {
  name                 = "test"
  environment          = "test"
  db_subnet_group_name = "test-db"
  security_group_ids   = ["sg-0123456789abcdef0"]
}

# ---------------------------------------------------------------------------
run "database_is_never_publicly_accessible" {
  command = plan

  # One of the most damaging single-checkbox mistakes in AWS. The subnets have
  # no internet route either, so this is defence in depth.
  assert {
    condition     = aws_db_instance.this.publicly_accessible == false
    error_message = "RDS must never be publicly accessible"
  }
}

# ---------------------------------------------------------------------------
run "storage_is_encrypted" {
  command = plan

  # Encryption cannot be enabled on an existing instance -- it requires a
  # snapshot, restore and cutover. Getting it right at creation is the only
  # cheap opportunity.
  assert {
    condition     = aws_db_instance.this.storage_encrypted
    error_message = "storage encryption must be enabled at creation; it cannot be turned on later without a rebuild"
  }
}

# ---------------------------------------------------------------------------
run "tls_is_enforced_at_the_database" {
  command = plan

  # Protects against a client misconfigured to disable TLS, which a security
  # group cannot detect.
  assert {
    condition = anytrue([
      for p in aws_db_parameter_group.this.parameter :
      p.name == "rds.force_ssl" && p.value == "1"
    ])
    error_message = "rds.force_ssl must be set so plaintext connections are refused"
  }
}

# ---------------------------------------------------------------------------
run "slow_queries_and_connections_are_logged" {
  command = plan

  assert {
    condition = anytrue([
      for p in aws_db_parameter_group.this.parameter :
      p.name == "log_min_duration_statement"
    ])
    error_message = "slow query logging is the most useful single Postgres diagnostic setting"
  }

  # Without exporting logs they live only on the instance and vanish with it.
  assert {
    condition     = contains(aws_db_instance.this.enabled_cloudwatch_logs_exports, "postgresql")
    error_message = "postgresql logs must be exported to CloudWatch"
  }
}

# ---------------------------------------------------------------------------
run "backups_are_retained_and_point_in_time_recovery_works" {
  command = plan

  assert {
    condition     = aws_db_instance.this.backup_retention_period >= 1
    error_message = "backup retention must be at least 1 day; zero disables point-in-time recovery entirely"
  }

  # Snapshots without tags are unattributable months later.
  assert {
    condition     = aws_db_instance.this.copy_tags_to_snapshot
    error_message = "tags must be copied to snapshots so they remain findable and attributable"
  }
}

# ---------------------------------------------------------------------------
run "rejects_backup_retention_of_zero" {
  command = plan

  variables {
    backup_retention_period = 0
  }

  expect_failures = [var.backup_retention_period]
}

# ---------------------------------------------------------------------------
run "deletion_protection_and_skipped_snapshot_is_contradictory" {
  command = plan

  variables {
    deletion_protection = true
    skip_final_snapshot = true
  }

  # Protecting the instance while discarding the backup that would survive it
  # is incoherent, and almost always a copy-paste error between environments.
  expect_failures = [aws_db_instance.this]
}

# ---------------------------------------------------------------------------
run "production_shape_is_expressible" {
  command = plan

  variables {
    multi_az                = true
    deletion_protection     = true
    skip_final_snapshot     = false
    backup_retention_period = 30
    apply_immediately       = false
  }

  assert {
    condition     = aws_db_instance.this.multi_az
    error_message = "Multi-AZ must be configurable for production"
  }

  assert {
    condition     = aws_db_instance.this.deletion_protection
    error_message = "deletion protection must be configurable"
  }

  # An immediate apply can restart the database in the middle of the day.
  assert {
    condition     = aws_db_instance.this.apply_immediately == false
    error_message = "production changes should wait for the maintenance window"
  }

  assert {
    condition     = aws_db_instance.this.final_snapshot_identifier != null
    error_message = "a final snapshot identifier must be set when snapshots are not skipped"
  }
}

# ---------------------------------------------------------------------------
run "credentials_go_to_secrets_manager" {
  command = plan

  assert {
    condition     = aws_secretsmanager_secret.master.name == "test/database/master"
    error_message = "master credentials should be stored in Secrets Manager"
  }

  # Zero means immediate irreversible deletion of a credential something may
  # still be using.
  assert {
    condition     = aws_secretsmanager_secret.master.recovery_window_in_days > 0
    error_message = "the secret must have a recovery window so an accidental delete is reversible"
  }
}

# ---------------------------------------------------------------------------
run "generated_password_avoids_characters_rds_rejects" {
  command = plan

  # RDS rejects / @ " and space in a master password. Generating one containing
  # them produces an apply that fails after provisioning has started.
  assert {
    condition     = !strcontains(random_password.master.override_special, "/")
    error_message = "the password charset must exclude characters RDS rejects"
  }

  assert {
    condition     = random_password.master.length >= 32
    error_message = "the master password should be at least 32 characters"
  }
}

# ---------------------------------------------------------------------------
run "rejects_a_default_master_username" {
  command = plan

  variables {
    master_username = "postgres"
  }

  # The first guess in any credential-stuffing attempt.
  expect_failures = [var.master_username]
}

# ---------------------------------------------------------------------------
run "storage_autoscaling_is_configured" {
  command = plan

  # Prevents the outage where the volume fills and writes start failing.
  assert {
    condition     = aws_db_instance.this.max_allocated_storage > aws_db_instance.this.allocated_storage
    error_message = "storage autoscaling should be enabled by default"
  }
}

# ---------------------------------------------------------------------------
run "enhanced_monitoring_role_is_created_when_enabled" {
  command = plan

  assert {
    condition     = length(aws_iam_role.monitoring) == 1
    error_message = "enhanced monitoring requires a role"
  }

  assert {
    condition     = aws_db_instance.this.monitoring_interval == 60
    error_message = "enhanced monitoring should be on by default; it sees OS-level pressure the hypervisor cannot"
  }
}

# ---------------------------------------------------------------------------
run "enhanced_monitoring_can_be_disabled" {
  command = plan

  variables {
    monitoring_interval = 0
  }

  assert {
    condition     = length(aws_iam_role.monitoring) == 0
    error_message = "no monitoring role should be created when the interval is 0"
  }
}
