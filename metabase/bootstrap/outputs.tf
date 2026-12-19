output "state_bucket" {
  description = "Terraform state bucket for backend.hcl."
  value       = aws_s3_bucket.state.id
}

output "state_kms_key_alias" {
  description = "KMS alias for backend.hcl kms_key_id."
  value       = aws_kms_alias.state.name
}

output "deploy_role_arns" {
  description = "Deployment role per environment; store as the AWS_DEPLOY_ROLE_ARN secret of the matching GitHub environment."
  value       = { for e, r in aws_iam_role.deploy : e => r.arn }
}

output "prod_plan_role_arn" {
  description = "Read-only prod plan role; store as AWS_PLAN_ROLE_ARN in the prod-plan GitHub environment."
  value       = local.create_plan_role ? aws_iam_role.plan[0].arn : null
}

output "breakglass_role_arn" {
  description = "Prod break-glass role, if created."
  value       = length(aws_iam_role.breakglass) > 0 ? aws_iam_role.breakglass[0].arn : null
}
