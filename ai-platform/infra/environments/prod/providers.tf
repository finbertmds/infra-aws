provider "aws" {
  region              = var.region
  allowed_account_ids = length(var.allowed_account_ids) > 0 ? var.allowed_account_ids : null

  default_tags {
    tags = merge(var.tags, {
      Project     = "ai-platform"
      Environment = "prod"
      ManagedBy   = "terraform"
      Repository  = "infra-aws/ai-platform"
    })
  }
}

# CloudFront-scoped WAF and ACM certificates must live in us-east-1.
provider "aws" {
  alias               = "us_east_1"
  region              = "us-east-1"
  allowed_account_ids = length(var.allowed_account_ids) > 0 ? var.allowed_account_ids : null

  default_tags {
    tags = merge(var.tags, {
      Project     = "ai-platform"
      Environment = "prod"
      ManagedBy   = "terraform"
      Repository  = "infra-aws/ai-platform"
    })
  }
}
