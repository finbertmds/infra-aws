provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]

  default_tags {
    tags = local.common_tags
  }
}

# Used only when tiproxy_nlb.cloudflare_zone_name is set. Set CLOUDFLARE_API_TOKEN with
# Zone:Zone:Read and Zone:DNS:Edit on that zone; never put it in tfvars.
provider "cloudflare" {}
