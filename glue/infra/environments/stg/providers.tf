provider "aws" {
  region = var.region
  # Credentials: AWS profile / SSO / environment — never in this repository.

  default_tags {
    tags = merge(var.tags, {
      Project     = var.project
      Environment = "stg"
      ManagedBy   = "terraform"
      Repository  = "infra-aws/glue"
    })
  }

  # Guard against applying to the wrong account (set allowed_account_ids in tfvars).
  allowed_account_ids = length(var.allowed_account_ids) > 0 ? var.allowed_account_ids : null
}
