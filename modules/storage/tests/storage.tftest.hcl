# Unit tests for the storage module.
#
# Focused on the S3 defaults that turn into incidents: public access, missing
# encryption, unbounded retention, and the ALB-log-delivery gotchas that fail
# silently.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }

  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }

  mock_data "aws_elb_service_account" {
    defaults = { arn = "arn:aws:iam::156460612806:root" }
  }

  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  name        = "test"
  environment = "test"
}

# ---------------------------------------------------------------------------
run "both_buckets_block_all_public_access" {
  command = plan

  # All four flags matter. Setting three of them is the classic near-miss:
  # block_public_policy alone still permits a public ACL.
  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.artifacts.block_public_acls,
      aws_s3_bucket_public_access_block.artifacts.block_public_policy,
      aws_s3_bucket_public_access_block.artifacts.ignore_public_acls,
      aws_s3_bucket_public_access_block.artifacts.restrict_public_buckets,
    ])
    error_message = "the artifacts bucket must block public access on all four settings"
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.logs.block_public_acls,
      aws_s3_bucket_public_access_block.logs.block_public_policy,
      aws_s3_bucket_public_access_block.logs.ignore_public_acls,
      aws_s3_bucket_public_access_block.logs.restrict_public_buckets,
    ])
    error_message = "the logs bucket must block public access on all four settings"
  }
}

# ---------------------------------------------------------------------------
run "acls_are_disabled_on_both_buckets" {
  command = plan

  assert {
    condition     = one(aws_s3_bucket_ownership_controls.artifacts.rule).object_ownership == "BucketOwnerEnforced"
    error_message = "ACLs must be disabled so access is governed by IAM and bucket policy only"
  }

  assert {
    condition     = one(aws_s3_bucket_ownership_controls.logs.rule).object_ownership == "BucketOwnerEnforced"
    error_message = "ACLs must be disabled on the logs bucket too"
  }
}

# ---------------------------------------------------------------------------
run "artifacts_use_sse_s3_when_no_kms_key_is_supplied" {
  command = plan

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.artifacts.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "artifacts should fall back to SSE-S3 when no KMS key is given"
  }
}

# ---------------------------------------------------------------------------
run "artifacts_use_kms_when_a_key_is_supplied" {
  command = plan

  variables {
    kms_key_arn = "arn:aws:kms:eu-west-1:123456789012:key/abcd1234-0000-0000-0000-000000000000"
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.artifacts.rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    error_message = "artifacts should use KMS when a key is supplied"
  }

  # Without a bucket key, every object operation is a separate KMS API call.
  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.artifacts.rule).bucket_key_enabled
    error_message = "bucket keys should be enabled with KMS to avoid per-object KMS charges"
  }
}

# ---------------------------------------------------------------------------
run "log_bucket_never_uses_kms" {
  command = plan

  variables {
    kms_key_arn = "arn:aws:kms:eu-west-1:123456789012:key/abcd1234-0000-0000-0000-000000000000"
  }

  # The ALB log delivery service cannot write to a bucket encrypted with a
  # customer-managed key. It fails SILENTLY -- the config applies, the ALB
  # reports nothing, and logs never appear. This must stay AES256 even when a
  # KMS key is configured for everything else.
  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.logs.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "the ALB log bucket must use SSE-S3; KMS breaks log delivery silently"
  }
}

# ---------------------------------------------------------------------------
run "log_lifecycle_transitions_then_expires" {
  command = plan

  assert {
    condition     = length(aws_s3_bucket_lifecycle_configuration.logs.rule) == 2
    error_message = "expected a transition/expiry rule and an incomplete-upload rule"
  }

  assert {
    condition = anytrue([
      for r in aws_s3_bucket_lifecycle_configuration.logs.rule :
      r.id == "transition-then-expire" && r.status == "Enabled"
    ])
    error_message = "logs must transition to cheaper storage and eventually expire"
  }
}

# ---------------------------------------------------------------------------
run "incomplete_uploads_are_aborted_on_both_buckets" {
  command = plan

  # Failed multipart uploads are billed but invisible in the console. Pure
  # waste that nobody notices until the bill arrives.
  assert {
    condition = anytrue([
      for r in aws_s3_bucket_lifecycle_configuration.artifacts.rule :
      r.id == "abort-incomplete-uploads" && r.status == "Enabled"
    ])
    error_message = "the artifacts bucket must abort incomplete multipart uploads"
  }

  assert {
    condition = anytrue([
      for r in aws_s3_bucket_lifecycle_configuration.logs.rule :
      r.id == "abort-incomplete-uploads" && r.status == "Enabled"
    ])
    error_message = "the logs bucket must abort incomplete multipart uploads"
  }
}

# ---------------------------------------------------------------------------
run "artifacts_are_versioned_by_default" {
  command = plan

  # Versioning is the only protection against an overwrite or delete.
  assert {
    condition     = one(aws_s3_bucket_versioning.artifacts.versioning_configuration).status == "Enabled"
    error_message = "artifact versioning should be on by default"
  }
}

# ---------------------------------------------------------------------------
run "artifacts_do_not_force_destroy_by_default" {
  command = plan

  # force_destroy is the difference between a failed destroy and a silently
  # emptied production bucket.
  assert {
    condition     = aws_s3_bucket.artifacts.force_destroy == false
    error_message = "force_destroy must default to false for the artifacts bucket"
  }
}

# ---------------------------------------------------------------------------
run "rejects_a_log_retention_shorter_than_a_month" {
  command = plan

  variables {
    log_retention_days = 7
  }

  expect_failures = [var.log_retention_days]
}

# ---------------------------------------------------------------------------
run "rejects_an_ia_transition_s3_will_not_accept" {
  command = plan

  variables {
    log_transition_days = 10
  }

  # S3 refuses transitions to STANDARD_IA before 30 days. Catching it in
  # validation beats discovering it in a failed apply.
  expect_failures = [var.log_transition_days]
}
