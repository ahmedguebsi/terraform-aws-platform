# Remote state.
#
# `bucket` is intentionally NOT hardcoded: it embeds an account id, so a fixed
# value breaks for anyone deploying into a different account. It is supplied at
# init time from a backend config file, which `make init ENV=dev` generates from
# the bootstrap outputs.
#
#   terraform init -backend-config=backend.hcl
#
# `use_lockfile = true` is Terraform 1.10+ native S3 locking. No DynamoDB table.

terraform {
  backend "s3" {
    key          = "dev/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
