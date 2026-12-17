output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "ecr_repository_arn" {
  value = aws_ecr_repository.app.arn
}

output "ci_role_arns" {
  description = "Set as GitLab CI/CD variables AWS_ROLE_BUILD, AWS_ROLE_PLAN, AWS_ROLE_DEPLOY_DEV, AWS_ROLE_DEPLOY_PROD."
  value = var.gitlab_project_path == null ? null : {
    build       = module.ci[0].build_role_arn
    plan        = module.ci[0].plan_role_arn
    deploy_dev  = module.ci[0].deploy_role_arns["dev"]
    deploy_prod = module.ci[0].deploy_role_arns["prod"]
  }
}
