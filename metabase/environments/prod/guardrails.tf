# Production-only safety rules. Every unsafe value fails at plan time, before any API call.
# Modules repeat the critical checks (RDS, ECS) as preconditions for defence in depth.

locals {
  ecr_digest_pattern = "^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$"
  prod_image_repo    = "${var.project_name}-${local.root_environment}"
}

resource "terraform_data" "production_guardrails" {
  input = var.environment

  lifecycle {
    precondition {
      condition     = var.rds_multi_az
      error_message = "prod: rds_multi_az must be true."
    }
    precondition {
      condition     = var.rds_deletion_protection
      error_message = "prod: rds_deletion_protection must be true."
    }
    precondition {
      condition     = !var.rds_skip_final_snapshot
      error_message = "prod: rds_skip_final_snapshot must be false (final snapshot required)."
    }
    precondition {
      condition     = var.rds_backup_retention_days >= 7
      error_message = "prod: rds_backup_retention_days must be at least 7."
    }
    precondition {
      condition     = can(regex(local.ecr_digest_pattern, var.metabase_image)) && strcontains(var.metabase_image, "/${local.prod_image_repo}@sha256:")
      error_message = "prod: metabase_image must be pinned by digest in the ${local.prod_image_repo} ECR repository (promoted from dev, never pulled from Docker Hub)."
    }
    precondition {
      condition     = var.ecs_desired_count >= 2 && var.ecs_min_capacity >= 2
      error_message = "prod: ecs_desired_count and ecs_min_capacity must be at least 2."
    }
    precondition {
      condition     = !var.enable_ecs_exec
      error_message = "prod: enable_ecs_exec must be false."
    }
    precondition {
      condition     = var.enable_waf
      error_message = "prod: enable_waf must be true."
    }
    precondition {
      condition     = var.alb_deletion_protection
      error_message = "prod: alb_deletion_protection must be true."
    }
    precondition {
      condition     = var.enable_alb_access_logs && var.enable_vpc_flow_logs
      error_message = "prod: enable_alb_access_logs and enable_vpc_flow_logs must be true."
    }
    precondition {
      condition     = var.nat_gateway_mode == "per_az"
      error_message = "prod: nat_gateway_mode must be per_az."
    }
    precondition {
      condition     = length(var.alb_ingress_cidrs) > 0
      error_message = "prod: alb_ingress_cidrs is empty, so nobody could reach Metabase. Set the allowed CIDRs."
    }
    precondition {
      condition     = length(var.alarm_email_addresses) > 0
      error_message = "prod: alarm_email_addresses must not be empty."
    }
    precondition {
      condition     = var.kms_deletion_window_days == 30 && var.secret_recovery_window_days == 30
      error_message = "prod: kms_deletion_window_days and secret_recovery_window_days must be 30."
    }
    precondition {
      condition     = var.pre_deploy_snapshot
      error_message = "prod: pre_deploy_snapshot must be true."
    }
  }
}

# Makes `terraform destroy` (and any plan that would remove this root's resources wholesale) fail.
# prevent_destroy cannot be set from a variable, so it lives here instead of in the modules.
# Decommissioning procedure: docs/deployment.md, "Decommissioning production".
resource "terraform_data" "destroy_guard" {
  input = "${var.project_name}-${var.environment}"

  lifecycle {
    prevent_destroy = true
  }
}
