# Cross-variable rules (fail at plan time with a clear message).
resource "terraform_data" "guards" {
  lifecycle {
    precondition {
      condition     = var.llm_provider != "bedrock" || (var.bedrock_model_id != "" && length(var.bedrock_resource_arns) > 0)
      error_message = "llm_provider = bedrock needs bedrock_model_id and bedrock_resource_arns."
    }
    precondition {
      condition     = var.llm_provider != "openai" || (var.openai_api_key_secret_arn != null && var.nat_mode != "none")
      error_message = "llm_provider = openai needs openai_api_key_secret_arn and NAT egress."
    }
    precondition {
      condition     = var.domain_name == null || var.hosted_zone_id != null
      error_message = "domain_name requires hosted_zone_id."
    }
    precondition {
      condition     = var.landing_domain_name == null || (var.domain_name != null && var.enable_landing)
      error_message = "landing_domain_name requires domain_name and enable_landing = true."
    }
    precondition {
      condition     = var.environment != "prod" || (!var.demo_auth && var.api.min_count >= 2 && var.db.multi_az && var.deletion_protection && var.db.final_snapshot)
      error_message = "prod requires demo_auth = false, api.min_count >= 2, db.multi_az, deletion_protection and db.final_snapshot."
    }
    precondition {
      condition     = !(var.expose_mcp && var.demo_auth)
      error_message = "expose_mcp needs real token issuance: disable demo_auth before exposing /mcp through CloudFront."
    }
    precondition {
      condition = var.nat_mode != "none" || length(setsubtract(
        ["ecr.api", "ecr.dkr", "logs", "secretsmanager", "sqs"], var.interface_endpoints
      )) == 0
      error_message = "nat_mode = none needs interface endpoints ecr.api, ecr.dkr, logs, secretsmanager and sqs (and bedrock-runtime for Bedrock)."
    }
  }
}
