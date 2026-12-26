terraform {
  required_version = ">= 1.14.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.46.0"
    }
  }

  # State is local and separate from the four application stacks. For team use,
  # configure an S3 backend with its own key, e.g. "data-platform-network/terraform.tfstate".
}
