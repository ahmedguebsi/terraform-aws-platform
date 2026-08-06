# Remote state backend.
#
# One bucket, versioned and encrypted, holding state for every environment under
# a distinct key. Terraform 1.10+ locks natively against S3, so there is no
# DynamoDB table here -- see versions.tf.

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = merge(
      {
        Project     = var.project
        ManagedBy   = "terraform"
        Component   = "bootstrap"
        Description = "Terraform remote state backend"
      },
      var.tags,
    )
  }
}

data "aws_caller_identity" "current" {}

locals {
  # Account id in the name makes it globally unique without the operator having
  # to invent one, and makes it obvious which account a bucket belongs to when
  # you are staring at a list of them.
  state_bucket_name = coalesce(
    var.state_bucket_name,
    "${var.project}-tfstate-${data.aws_caller_identity.current.account_id}",
  )
}

# ---------------------------------------------------------------------------
# Encryption key
# ---------------------------------------------------------------------------
# State files contain every value Terraform knows, including RDS passwords and
# any secret passed as a variable. SSE-S3 would encrypt at rest, but a
# customer-managed KMS key adds two things that matter: an audit trail of every
# decrypt in CloudTrail, and the ability to revoke access to historical state by
# disabling one key.
resource "aws_kms_key" "state" {
  description             = "${var.project} Terraform state encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  # Deliberately not restricting the key policy beyond the account root here.
  # A tighter policy is correct in a mature setup, but a key policy that locks
  # out the only principal able to fix it is unrecoverable -- there is no break
  # glass for KMS. Tighten it once your access model is stable.
  policy = data.aws_iam_policy_document.state_key.json
}

data "aws_iam_policy_document" "state_key" {
  statement {
    sid       = "AccountRootFullAccess"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
}

resource "aws_kms_alias" "state" {
  name          = "alias/${var.project}-tfstate"
  target_key_id = aws_kms_key.state.key_id
}

# ---------------------------------------------------------------------------
# State bucket
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "state" {
  bucket = local.state_bucket_name

  # Refuse to destroy the bucket holding every environment's state. Removing
  # this line should require a deliberate, reviewed commit -- which is the point.
  lifecycle {
    prevent_destroy = true
  }
}

# Versioning is not optional. Without it, a corrupted or truncated write is
# unrecoverable, and `terraform state rm` run against the wrong resource has no
# undo. With it, you restore the previous object version and carry on.
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
    # Cuts KMS request cost and latency dramatically by caching a data key per
    # bucket-prefix rather than calling KMS on every object operation. State
    # files are small and frequently written, so this matters.
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    # Disables ACLs entirely; access is governed by bucket policy and IAM only.
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  # Ordering dependency, not stylistic: applying a lifecycle rule that expires
  # noncurrent versions before versioning is enabled is a no-op, and Terraform
  # will not infer the relationship.
  depends_on = [aws_s3_bucket_versioning.state]

  rule {
    id     = "expire-noncurrent-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_retention_days
      # Always keep the last few regardless of age, so a project that has been
      # dormant for a year still has an undo.
      newer_noncurrent_versions = 10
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

# Reject any request that is not TLS, and any write that is not KMS-encrypted.
# Belt and braces: the bucket already defaults to KMS, but a client can override
# encryption headers on PUT, and this makes that impossible.
resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}

data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid    = "DenyUnencryptedObjectUploads"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.state.arn}/*"]

    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["aws:kms"]
    }
  }
}
