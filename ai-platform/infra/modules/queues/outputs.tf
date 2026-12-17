output "queues" {
  description = "Logical name => { url, arn, name, dlq_url, dlq_arn, dlq_name, visibility_timeout }."
  value = {
    for k, q in aws_sqs_queue.this : k => {
      url                = q.url
      arn                = q.arn
      name               = q.name
      dlq_url            = aws_sqs_queue.dlq[k].url
      dlq_arn            = aws_sqs_queue.dlq[k].arn
      dlq_name           = aws_sqs_queue.dlq[k].name
      visibility_timeout = q.visibility_timeout_seconds
    }
  }
}
