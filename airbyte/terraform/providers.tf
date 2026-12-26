provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]

  default_tags {
    tags = local.common_tags
  }
}

# Used only by the optional public HTTPS module. Set CLOUDFLARE_API_TOKEN with
# Zone:Zone:Read and Zone:DNS:Edit on the selected zone; never put it in tfvars.
provider "cloudflare" {}
