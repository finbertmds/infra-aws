output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "ecr_repository_arn" {
  value = aws_ecr_repository.app.arn
}

output "ci_role_arns" {
  description = "Set as GitLab CI/CD variables AWS_ROLE_BUILD, AWS_ROLE_PLAN, AWS_ROLE_DEPLOY_DEV, AWS_ROLE_DEPLOY_PROD."
  value = !var.enable_gitlab_ci ? null : {
    build       = module.ci[0].build_role_arn
    plan        = module.ci[0].plan_role_arn
    deploy_dev  = module.ci[0].deploy_role_arns["dev"]
    deploy_prod = module.ci[0].deploy_role_arns["prod"]
  }
}

output "ci_user_name" {
  description = "IAM user to create the GitLab CI access key for (not managed by Terraform)."
  value       = var.enable_gitlab_ci ? module.ci[0].user_name : null
}
