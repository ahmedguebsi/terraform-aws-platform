config {
  # Walk every module and environment rather than only the working directory.
  call_module_type = "all"
  force            = false
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

plugin "aws" {
  enabled = true
  version = "0.35.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"

  # "deep" would call AWS to validate instance types, AMIs and IAM policies
  # against reality. Genuinely useful, but it needs credentials, which means it
  # cannot run on a fork's pull request. Left off so the same command works
  # everywhere; run `tflint --deep` manually when you want it.
  deep_check = false
}

# ---------------------------------------------------------------------------
# Naming and hygiene
# ---------------------------------------------------------------------------
rule "terraform_naming_convention" {
  enabled = true
  format  = "snake_case"
}

rule "terraform_documented_variables" {
  enabled = true
}

rule "terraform_documented_outputs" {
  enabled = true
}

rule "terraform_typed_variables" {
  enabled = true
}

# Every module pins `required_version` and provider constraints in versions.tf.
# Without this an upgrade to a new major provider version happens silently on
# whichever machine runs init next.
rule "terraform_required_version" {
  enabled = true
}

rule "terraform_required_providers" {
  enabled = true
}

rule "terraform_unused_declarations" {
  enabled = true
}

rule "terraform_comment_syntax" {
  enabled = true
}

# ---------------------------------------------------------------------------
# Deliberately disabled
# ---------------------------------------------------------------------------
# This repository standardises on `name` plus a `Name` tag applied through
# default_tags at the provider level, which the rule cannot see. It would flag
# every resource despite the tags being present on all of them.
rule "aws_resource_missing_tags" {
  enabled = false
}
