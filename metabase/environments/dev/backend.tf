# State stays in this environment directory; no S3 backend configuration is needed.
terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
}
