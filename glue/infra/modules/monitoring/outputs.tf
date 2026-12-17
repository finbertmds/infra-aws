output "sns_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "glue_log_group_name" {
  value = aws_cloudwatch_log_group.glue.name
}

output "glue_log_group_arn" {
  value = aws_cloudwatch_log_group.glue.arn
}

output "sfn_log_group_arn" {
  value = aws_cloudwatch_log_group.sfn.arn
}

output "dlq_arn" {
  value = aws_sqs_queue.dlq.arn
}

output "dlq_url" {
  value = aws_sqs_queue.dlq.id
}
