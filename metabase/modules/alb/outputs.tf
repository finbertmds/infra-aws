output "alb_arn" {
  description = "ALB ARN."
  value       = aws_lb.this.arn
}

output "alb_arn_suffix" {
  description = "ALB ARN suffix for CloudWatch metrics."
  value       = aws_lb.this.arn_suffix
}

output "alb_dns_name" {
  description = "ALB DNS name."
  value       = aws_lb.this.dns_name
}

output "target_group_arn" {
  description = "Target group ARN."
  value       = aws_lb_target_group.this.arn
}

output "target_group_arn_suffix" {
  description = "Target group ARN suffix for CloudWatch metrics."
  value       = aws_lb_target_group.this.arn_suffix
}

output "url" {
  description = "Public URL."
  value       = "https://${var.hostname}"
}

output "https_listener_arn" {
  description = "HTTPS listener ARN."
  value       = aws_lb_listener.https.arn
}

output "acm_dns_validation_records" {
  description = "CNAME records for ACM DNS validation. With external DNS, create these as DNS-only records before the full apply."
  value = local.create_certificate ? {
    for o in aws_acm_certificate.this[0].domain_validation_options : o.domain_name => {
      name  = o.resource_record_name
      type  = o.resource_record_type
      value = o.resource_record_value
    }
  } : {}
}

output "external_dns_record" {
  description = "Application CNAME to create at the external DNS provider, or null for Route 53."
  value = local.manage_route53 ? null : {
    name  = var.hostname
    type  = "CNAME"
    value = aws_lb.this.dns_name
  }
}
