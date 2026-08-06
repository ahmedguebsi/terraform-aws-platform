# Remote state. See environments/dev/backend.tf for why `bucket` is supplied at
# init time rather than hardcoded.
#
#   terraform init -backend-config=backend.hcl

terraform {
  backend "s3" {
    key          = "staging/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
