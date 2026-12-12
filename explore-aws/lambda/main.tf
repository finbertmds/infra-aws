data "archive_file" "web" {
  type             = "zip"
  source_file      = "${path.module}/app.py"
  output_path      = "${path.module}/web-app.zip"
  output_file_mode = "0644"
}

data "aws_iam_policy_document" "assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "web" {
  name               = "${var.function_name}-role"
  assume_role_policy = data.aws_iam_policy_document.assume_role.json
}

resource "aws_cloudwatch_log_group" "web" {
  name              = "/aws/lambda/${var.function_name}"
  retention_in_days = 7
}

data "aws_iam_policy_document" "logs" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.web.arn}:log-stream:*"]
  }
}

resource "aws_iam_role_policy" "logs" {
  name   = "write-lambda-logs"
  role   = aws_iam_role.web.name
  policy = data.aws_iam_policy_document.logs.json
}

resource "aws_lambda_function" "web" {
  function_name    = var.function_name
  role             = aws_iam_role.web.arn
  runtime          = "python3.13"
  handler          = "app.handler"
  filename         = data.archive_file.web.output_path
  source_code_hash = data.archive_file.web.output_base64sha256
  timeout          = 5

  depends_on = [aws_iam_role_policy.logs]
}

resource "aws_lambda_function_url" "web" {
  function_name      = aws_lambda_function.web.function_name
  authorization_type = "NONE"
}
