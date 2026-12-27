###############################################################################
# Step 2: account-wide resources shared by dev and prod:
#   * ECR repository (immutable tags, scan on push) for the single app image
#   * IAM user for GitLab CI + CI roles (build / plan / deploy-dev / deploy-prod)
###############################################################################

terraform {
  required_version = ">= 1.11.0, < 2.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.46.0"
    }
  }
  backend "s3" {} # terraform init -backend-config=backend.hcl
}

provider "aws" {
  region              = var.region
  allowed_account_ids = length(var.allowed_account_ids) > 0 ? var.allowed_account_ids : null
  default_tags {
    tags = { Project = "ai-platform", Environment = "shared", ManagedBy = "terraform" }
  }
}

resource "aws_ecr_repository" "app" {
  name                 = "${var.project}/app"
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration {
    scan_on_push = true
  }
  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after 14 days"
        selection    = { tagStatus = "untagged", countType = "sinceImagePushed", countUnit = "days", countNumber = 14 }
        action       = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the last 50 tagged images (rollback window)"
        selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 50 }
        action       = { type = "expire" }
      },
    ]
  })
}

module "ci" {
  count              = var.enable_gitlab_ci ? 1 : 0
  source             = "../modules/ci_access"
  project            = var.project
  ecr_repository_arn = aws_ecr_repository.app.arn
  state_bucket       = var.state_bucket
}
