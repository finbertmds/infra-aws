# Manage the application CNAME and DNS validation for Terraform-issued certificates.
data "cloudflare_zone" "this" {
  count = var.dns_provider == "cloudflare" ? 1 : 0

  filter = {
    name = var.cloudflare_zone_name
  }
}

resource "cloudflare_dns_record" "metabase" {
  count = var.dns_provider == "cloudflare" ? 1 : 0

  zone_id = data.cloudflare_zone.this[0].id
  name    = var.metabase_hostname
  type    = "CNAME"
  content = module.stack.alb_dns_name
  ttl     = 1
  # Keep direct client source IPs for the ALB office/VPN allowlist.
  proxied = false
  comment = "Managed by Terraform: ${var.project_name}-${var.environment}"
}

# A single-domain certificate needs one validation CNAME. The count is known on
# the first plan, even while ACM's generated record name and value are unknown.
resource "cloudflare_dns_record" "acm_validation" {
  count = var.dns_provider == "cloudflare" && var.acm_certificate_arn == null ? 1 : 0

  zone_id = data.cloudflare_zone.this[0].id
  name    = trimsuffix(one(values(module.stack.acm_dns_validation_records)).name, ".")
  type    = "CNAME"
  content = trimsuffix(one(values(module.stack.acm_dns_validation_records)).value, ".")
  ttl     = 1
  proxied = false
  comment = "Managed by Terraform: ${var.project_name}-${var.environment} ACM validation"
}
