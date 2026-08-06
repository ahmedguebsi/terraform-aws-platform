# S3 buckets.
#
#   artifacts  Application builds, config, anything the instances pull at boot.
#   logs       ALB access logs.
#
# Both get the same baseline: public access blocked at the bucket level,
# encryption on by default, ACLs disabled, TLS enforced by policy. That baseline
# is applied as separate resources rather than inline arguments because AWS
# split them into distinct APIs; the inline form is deprecated and, worse, gives
# a false sense of completeness.

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# The ALB log delivery principal differs per region. This data source returns
# the right account id, which is far more robust than the hardcoded lookup
# tables that litter older modules and silently break in new regions.
data "aws_elb_service_account" "current" {}

locals {
  # Account id suffix makes the name globally unique without the caller having
  # to invent one, and makes bucket ownership obvious at a glance.
  artifacts_bucket_name = "${var.name}-artifacts-${data.aws_caller_identity.current.account_id}"
  logs_bucket_name      = "${var.name}-logs-${data.aws_caller_identity.current.account_id}"

  tags = merge({ Module = "storage" }, var.tags)
}

# ---------------------------------------------------------------------------
# Artifacts
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "artifacts" {
  bucket        = local.artifacts_bucket_name
  force_destroy = var.force_destroy

  tags = merge(local.tags, { Name = local.artifacts_bucket_name, Purpose = "artifacts" })
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    # Disables ACLs entirely. Access is IAM and bucket policy only, which is one
    # fewer mechanism that can accidentally make an object public.
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  versioning_configuration {
    status = var.enable_versioning ? "Enabled" : "Disabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = var.kms_key_arn != null ? "aws:kms" : "AES256"
      kms_master_key_id = var.kms_key_arn
    }
    # Caches a data key per bucket-prefix instead of calling KMS per object.
    # Only meaningful with KMS, harmless otherwise.
    bucket_key_enabled = var.kms_key_arn != null
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  # Expiring noncurrent versions before versioning exists is a silent no-op.
  depends_on = [aws_s3_bucket_versioning.artifacts]

  rule {
    id     = "expire-noncurrent-versions"
    status = var.enable_versioning ? "Enabled" : "Disabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.artifact_retention_days
    }
  }

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    # Failed multipart uploads leave parts that are billed but invisible in the
    # console. This is pure waste nobody notices until the bill arrives.
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_policy" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id
  policy = data.aws_iam_policy_document.artifacts.json

  # A bucket policy applied before public access is blocked leaves a window,
  # however brief, where a permissive statement could take effect.
  depends_on = [aws_s3_bucket_public_access_block.artifacts]
}

data "aws_iam_policy_document" "artifacts" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.artifacts.arn,
      "${aws_s3_bucket.artifacts.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

# ---------------------------------------------------------------------------
# Access logs
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "logs" {
  bucket = local.logs_bucket_name
  # Logs bucket always allows destroy: it holds no irreplaceable state, and a
  # teardown blocked by thousands of log objects is pure friction.
  force_destroy = true

  tags = merge(local.tags, { Name = local.logs_bucket_name, Purpose = "access-logs" })
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# SSE-S3, deliberately, NOT KMS.
#
# The ALB log delivery service cannot write to a KMS-encrypted bucket with a
# customer-managed key. The failure mode is nasty: the bucket accepts the
# configuration, the ALB reports no error, and logs simply never appear. This is
# one of the most common "why are my ALB logs empty" causes.
resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    id     = "transition-then-expire"
    status = "Enabled"

    filter {}

    # Write-once, read-rarely: exactly what Infrequent Access is priced for.
    transition {
      days          = var.log_transition_days
      storage_class = "STANDARD_IA"
    }

    expiration {
      days = var.log_retention_days
    }
  }

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id
  policy = data.aws_iam_policy_document.logs.json

  depends_on = [aws_s3_bucket_public_access_block.logs]
}

data "aws_iam_policy_document" "logs" {
  # Older regions use a per-region ELB service ACCOUNT; newer ones use the
  # logdelivery service principal. Granting both is what makes this module work
  # in every region without a lookup table that goes stale.
  statement {
    sid    = "ALBLogDeliveryLegacyAccount"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = [data.aws_elb_service_account.current.arn]
    }

    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/alb/*"]
  }

  statement {
    sid    = "ALBLogDeliveryServicePrincipal"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"]
    }

    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/alb/*"]

    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
  }

  statement {
    sid    = "ALBLogDeliveryAclCheck"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"]
    }

    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.logs.arn]
  }

  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.logs.arn,
      "${aws_s3_bucket.logs.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}
