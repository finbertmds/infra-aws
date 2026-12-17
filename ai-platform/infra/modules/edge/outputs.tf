output "distribution_id" {
  value = aws_cloudfront_distribution.app.id
}

output "distribution_domain_name" {
  value = aws_cloudfront_distribution.app.domain_name
}

output "public_base_url" {
  value = var.domain_name != null ? "https://${var.domain_name}" : "https://${aws_cloudfront_distribution.app.domain_name}"
}

output "spa_bucket" {
  value = aws_s3_bucket.spa.bucket
}

output "landing_bucket" {
  value = var.enable_landing ? aws_s3_bucket.landing[0].bucket : null
}

output "landing_distribution_id" {
  value = var.enable_landing ? aws_cloudfront_distribution.landing[0].id : null
}

output "web_acl_arn" {
  value = aws_wafv2_web_acl.this.arn
}

output "vpc_origin_id" {
  value = aws_cloudfront_vpc_origin.alb.id
}
