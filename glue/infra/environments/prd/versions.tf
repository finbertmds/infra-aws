terraform {
  required_version = ">= 1.10" # S3 native state locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }

  # Partial configuration: values come from backend.hcl (see backend.hcl.example)
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}
