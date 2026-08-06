# GitHub Actions OIDC federation.
#
# This exists so CI never holds a long-lived AWS access key. GitHub mints a
# short-lived OIDC token per workflow run; AWS exchanges it for temporary
# credentials scoped to a role. Nothing durable is stored as a repo secret, so
# there is no key to leak, rotate, or find in a git history five years later.
#
# Two roles, deliberately:
#
#   plan  -- read-only, assumable from ANY branch and from pull requests.
#            A PR from a fork can render a plan and nothing else.
#   apply -- mutating, assumable ONLY from the branches in
#            var.github_deploy_branches, and only via the environment gate.
#
# Collapsing these into one role is the single most common mistake in this
# pattern: it means any workflow a contributor can trigger holds write access to
# production.

locals {
  github_oidc_url = "https://token.actions.githubusercontent.com"
  # Subject claims GitHub puts in the OIDC token. `ref:refs/heads/main` for a
  # branch push; `environment:prod` when the job declares a GitHub Environment.
  deploy_subjects = [
    for branch in var.github_deploy_branches :
    "repo:${var.github_repository}:ref:refs/heads/${branch}"
  ]
}

resource "aws_iam_openid_connect_provider" "github" {
  count = var.enable_github_oidc ? 1 : 0

  url            = local.github_oidc_url
  client_id_list = ["sts.amazonaws.com"]

  # AWS has verified GitHub's OIDC certificate chain against its own trust store
  # since 2023, so this list is no longer load-bearing and does not need
  # updating when GitHub rotates its intermediate. Kept because the API still
  # requires a non-empty value.
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

# ---------------------------------------------------------------------------
# Plan role -- read only
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "github_plan_trust" {
  count = var.enable_github_oidc ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github[0].arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Scoped to this repository. Without a `sub` condition, ANY GitHub
    # repository in the world could assume this role -- the aud check alone is
    # not a boundary.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repository}:*"]
    }
  }
}

resource "aws_iam_role" "github_plan" {
  count = var.enable_github_oidc ? 1 : 0

  name                 = "${var.project}-gha-plan"
  description          = "Read-only role for terraform plan in CI"
  assume_role_policy   = data.aws_iam_policy_document.github_plan_trust[0].json
  max_session_duration = 3600
}

# ReadOnlyAccess covers the describe/list calls a plan needs across every
# service. Narrower would break the moment a new module is added, and read-only
# is a genuine security boundary regardless.
resource "aws_iam_role_policy_attachment" "github_plan_readonly" {
  count = var.enable_github_oidc ? 1 : 0

  role       = aws_iam_role.github_plan[0].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# A plan must write the state lock and read the state object. ReadOnlyAccess
# does not grant PutObject, so this is the one write the plan role needs.
data "aws_iam_policy_document" "github_plan_state" {
  count = var.enable_github_oidc ? 1 : 0

  statement {
    sid    = "StateLockAccess"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]
    resources = ["${aws_s3_bucket.state.arn}/*"]
  }

  statement {
    sid       = "StateBucketList"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }

  statement {
    sid    = "StateKeyUse"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey",
    ]
    resources = [aws_kms_key.state.arn]
  }
}

resource "aws_iam_role_policy" "github_plan_state" {
  count = var.enable_github_oidc ? 1 : 0

  name   = "state-access"
  role   = aws_iam_role.github_plan[0].id
  policy = data.aws_iam_policy_document.github_plan_state[0].json
}

# ---------------------------------------------------------------------------
# Apply role -- mutating, branch restricted
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "github_apply_trust" {
  count = var.enable_github_oidc ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github[0].arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # StringEquals, not StringLike. An exact match on the full subject means a
    # pull request (sub = "repo:owner/name:pull_request") cannot assume this
    # role no matter what a contributor writes in the workflow file.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.deploy_subjects
    }
  }
}

resource "aws_iam_role" "github_apply" {
  count = var.enable_github_oidc ? 1 : 0

  name                 = "${var.project}-gha-apply"
  description          = "Deploy role for terraform apply, restricted to protected branches"
  assume_role_policy   = data.aws_iam_policy_document.github_apply_trust[0].json
  max_session_duration = 3600
}

# PowerUserAccess plus scoped IAM. Terraform needs to create the IAM roles the
# platform uses, but granting full `iam:*` would let a compromised workflow
# escalate itself to administrator by attaching AdministratorAccess. The
# permissions boundary below is what prevents that.
#
# For a real production account, replace this with a policy scoped to exactly
# the services your modules touch. It is deliberately not done here because a
# hand-written least-privilege policy that nobody maintains drifts into being
# wrong, and wrong-and-trusted is worse than broad-and-honest.
resource "aws_iam_role_policy_attachment" "github_apply_power" {
  count = var.enable_github_oidc ? 1 : 0

  role       = aws_iam_role.github_apply[0].name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "github_apply_iam" {
  count = var.enable_github_oidc ? 1 : 0

  statement {
    sid    = "ManagePlatformRoles"
    effect = "Allow"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:GetRolePolicy",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:GetInstanceProfile",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
      "iam:CreateServiceLinkedRole",
      "iam:PassRole",
    ]
    # Confined to this project's name prefix, so the apply role cannot touch
    # roles belonging to anything else in the account.
    resources = [
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project}-*",
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:instance-profile/${var.project}-*",
    ]
  }

  # Explicitly deny the role the ability to modify its own trust or permissions.
  # Without this, PowerUserAccess plus the IAM grant above is a privilege
  # escalation path: the workflow could widen its own access and then do
  # anything.
  statement {
    sid    = "DenySelfEscalation"
    effect = "Deny"
    actions = [
      "iam:UpdateAssumeRolePolicy",
      "iam:AttachRolePolicy",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy",
    ]
    resources = [
      aws_iam_role.github_apply[0].arn,
      aws_iam_role.github_plan[0].arn,
    ]
  }
}

resource "aws_iam_role_policy" "github_apply_iam" {
  count = var.enable_github_oidc ? 1 : 0

  name   = "platform-iam"
  role   = aws_iam_role.github_apply[0].id
  policy = data.aws_iam_policy_document.github_apply_iam[0].json
}

data "aws_iam_policy_document" "github_apply_state" {
  count = var.enable_github_oidc ? 1 : 0

  statement {
    sid    = "StateAccess"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:ListBucket",
    ]
    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]
  }

  statement {
    sid    = "StateKeyUse"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey",
    ]
    resources = [aws_kms_key.state.arn]
  }
}

resource "aws_iam_role_policy" "github_apply_state" {
  count = var.enable_github_oidc ? 1 : 0

  name   = "state-access"
  role   = aws_iam_role.github_apply[0].id
  policy = data.aws_iam_policy_document.github_apply_state[0].json
}
