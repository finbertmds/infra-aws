output "url" {
  description = "Public Airbyte Web UI URL. Airbyte must be running and the target healthy."
  value       = "https://${var.domain_name}"
}

output "alb_dns_name" {
  description = "ALB hostname used by the Cloudflare CNAME."
  value       = aws_lb.airbyte.dns_name
}

output "certificate_arn" {
  description = "ACM certificate attached to the HTTPS listener."
  value       = aws_acm_certificate_validation.airbyte.certificate_arn
}

output "target_group_arn" {
  description = "Target group to inspect when troubleshooting 502/503 responses."
  value       = aws_lb_target_group.airbyte.arn
}

output "access_log_bucket" {
  description = "Private SSE-S3 bucket containing ALB access logs."
  value       = aws_s3_bucket.access_logs.id
}
