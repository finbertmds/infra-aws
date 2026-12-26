terraform {
  required_version = ">= 1.14.0, < 2.0.0"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.30.0"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "6.46.0"
    }
  }

  # State is local (terraform.tfstate in this directory, ignored by .gitignore),
  # separate from the TiDB lab state. For team use, configure an S3 backend with
  # a key such as "airflow-lab/terraform.tfstate" (never the TiDB key).
}
