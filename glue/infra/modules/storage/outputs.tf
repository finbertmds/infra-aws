output "data_bucket_name" {
  value = aws_s3_bucket.this["data"].id
}

output "data_bucket_arn" {
  value = aws_s3_bucket.this["data"].arn
}

output "etl_bucket_name" {
  value = aws_s3_bucket.this["etl"].id
}

output "etl_bucket_arn" {
  value = aws_s3_bucket.this["etl"].arn
}
