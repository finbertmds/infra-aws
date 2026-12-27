output "user_name" {
  value = aws_iam_user.ci.name
}

output "build_role_arn" {
  value = aws_iam_role.build.arn
}

output "plan_role_arn" {
  value = aws_iam_role.plan.arn
}

output "deploy_role_arns" {
  value = { for k, r in aws_iam_role.deploy : k => r.arn }
}
