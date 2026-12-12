output "function_url" {
  description = "Public HTTPS address of the Lambda web app."
  value       = aws_lambda_function_url.web.function_url
}
