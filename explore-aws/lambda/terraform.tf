terraform {
  required_version = ">= 1.14.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.46.0"
    }

    archive = {
      source  = "hashicorp/archive"
      version = "2.8.1"
    }
  }
}
