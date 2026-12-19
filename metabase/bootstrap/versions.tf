terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.46"
    }
  }

  # First run uses local state. Afterwards migrate it into the bucket it created:
  #   terraform init -migrate-state -backend-config=backend.hcl
  # with key = "metabase/bootstrap/terraform.tfstate". Uncomment the line below first.
  # backend "s3" {}
}
