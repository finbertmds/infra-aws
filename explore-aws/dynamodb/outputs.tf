output "table_name" {
  description = "Name of the DynamoDB exercise table."
  value       = aws_dynamodb_table.main.name
}
