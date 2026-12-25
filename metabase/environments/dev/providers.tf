provider "aws" {
  region              = var.aws_region
  allowed_account_ids = var.allowed_account_ids

  default_tags {
    tags = merge(var.additional_tags, {
      Project     = var.project_name
      Environment = var.environment
      Stack       = "${var.project_name}-${var.environment}"
      ManagedBy   = "terraform"
      Owner       = var.owner
      CostCenter  = var.cost_center
    })
  }
}

# Authentication comes from CLOUDFLARE_API_TOKEN, never from Terraform variables.
provider "cloudflare" {}
