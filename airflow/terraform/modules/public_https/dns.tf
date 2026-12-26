data "cloudflare_zone" "this" {
  filter = { name = var.cloudflare_zone_name }
}

resource "aws_acm_certificate" "airflow" {
  domain_name       = var.domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Single-domain certificate: exactly one validation CNAME, known at plan time.
resource "cloudflare_dns_record" "acm_validation" {
  zone_id = data.cloudflare_zone.this.id
  name    = trimsuffix(one(aws_acm_certificate.airflow.domain_validation_options).resource_record_name, ".")
  type    = "CNAME"
  content = trimsuffix(one(aws_acm_certificate.airflow.domain_validation_options).resource_record_value, ".")
  ttl     = 1
  proxied = false
  comment = "Managed by Terraform: ${local.name} ACM validation"
}

resource "aws_acm_certificate_validation" "airflow" {
  certificate_arn         = aws_acm_certificate.airflow.arn
  validation_record_fqdns = [cloudflare_dns_record.acm_validation.name]

  timeouts {
    create = "45m"
  }
}

resource "cloudflare_dns_record" "airflow" {
  zone_id = data.cloudflare_zone.this.id
  name    = var.domain_name
  type    = "CNAME"
  content = aws_lb.airflow.dns_name
  ttl     = 1
  # DNS only: browser TLS terminates at the ALB using ACM, no Cloudflare TLS mode dependency.
  proxied = false
  comment = "Managed by Terraform: ${local.name}"

  depends_on = [aws_lb_listener.https, aws_lb_listener_rule.airflow, aws_lb_listener_rule.block_execution_api]
}
