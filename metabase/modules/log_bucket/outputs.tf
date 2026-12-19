output "bucket_id" {
  description = "Log bucket name."
  value       = aws_s3_bucket.this.id
}

output "bucket_arn" {
  description = "Log bucket ARN."
  value       = aws_s3_bucket.this.arn
}
