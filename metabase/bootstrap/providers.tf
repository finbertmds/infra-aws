provider "aws" {
  region              = var.aws_region
  allowed_account_ids = var.allowed_account_ids

  default_tags {
    tags = {
      Project   = var.project_name
      Stack     = "${var.project_name}-bootstrap"
      ManagedBy = "terraform"
      Owner     = var.owner
    }
  }
}
