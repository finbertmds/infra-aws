# Metabase on AWS - environment-aware Terraform commands.
#   make <target> ENV=dev|prod
# Credentials: export AWS_PROFILE, or put it in environments/$(ENV)/.env (git-ignored).

# Include flags in SHELL for macOS GNU Make 3.81, which ignores .SHELLFLAGS.
SHELL := /usr/bin/env bash -euo pipefail
.SHELLFLAGS := -c
.DEFAULT_GOAL := help

ENV ?=
ALLOWED_ENVS := dev prod
DIR := environments/$(ENV)
TF := terraform -chdir=$(DIR)
PLAN := tfplan-$(ENV)
DESTROY_PLAN := tfplan-destroy-$(ENV)

-include $(DIR)/.env
# Empty AWS variables override the CLI credential/region defaults with invalid values.
ifneq ($(strip $(AWS_PROFILE)),)
export AWS_PROFILE
else
unexport AWS_PROFILE
endif
ifneq ($(strip $(AWS_REGION)),)
export AWS_REGION
else
unexport AWS_REGION
endif

.PHONY: help check-env init init-migrate validate validate-all test scan plan apply status ecr plan-destroy destroy fmt

help: ## Show targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'
	@echo "  ENV must be one of: $(ALLOWED_ENVS)"

check-env:
	@if [[ -z "$(ENV)" ]]; then echo "ENV is required: make <target> ENV=dev|prod" >&2; exit 2; fi
	@if [[ " $(ALLOWED_ENVS) " != *" $(ENV) "* ]]; then echo "ENV=$(ENV) is not allowed. Use one of: $(ALLOWED_ENVS)" >&2; exit 2; fi

fmt: ## Format all Terraform files
	terraform fmt -recursive

init: check-env ## Initialize providers and the local state backend
	$(TF) init -input=false

init-migrate: check-env ## Copy an existing backend state to local state (asks for confirmation)
	$(TF) init -migrate-state

validate: check-env ## fmt check, validate, offline tests, config checks (no AWS calls)
	terraform fmt -check -recursive
	@test -d $(DIR)/.terraform || $(TF) init -backend=false -input=false >/dev/null
	$(TF) validate
	$(TF) test
	scripts/check-env-config.sh $(ENV)
	@if command -v tflint >/dev/null; then tflint --init --config="$(CURDIR)/.tflint.hcl" >/dev/null && tflint --chdir=$(DIR) --config="$(CURDIR)/.tflint.hcl"; else echo "skip: tflint not installed"; fi

validate-all: ## validate both environments
	$(MAKE) validate ENV=dev
	$(MAKE) validate ENV=prod

scan: check-env ## Security scan with trivy and checkov (if installed)
	@if command -v trivy >/dev/null; then trivy config --exit-code 1 --severity HIGH,CRITICAL --ignorefile .trivyignore .; else echo "skip: trivy not installed"; fi
	@if command -v checkov >/dev/null; then checkov -d . --framework terraform --quiet --config-file .checkov.yaml; else echo "skip: checkov not installed"; fi

plan: check-env ## terraform plan to tfplan-$(ENV)
	@test -f $(DIR)/terraform.tfvars || { echo "Missing $(DIR)/terraform.tfvars. Copy terraform.tfvars.example and fill it in." >&2; exit 1; }
	$(TF) plan -input=false -out=$(PLAN) $(PLAN_ARGS)

apply: check-env ## Apply the saved plan (prod asks for typed confirmation)
	@test -f $(DIR)/$(PLAN) || { echo "No saved plan. Run: make plan ENV=$(ENV)" >&2; exit 1; }
	@$(TF) show -no-color $(PLAN) | grep -E '^Plan:|No changes' || true
	@if [[ "$(ENV)" == "prod" ]]; then \
	  if $(TF) show -json $(PLAN) | python3 -c 'import json,sys; p=json.load(sys.stdin); sys.exit(0 if any("delete" in r["change"]["actions"] for r in p.get("resource_changes",[])) else 1)'; then \
	    echo "WARNING: this prod plan DELETES or REPLACES resources." >&2; \
	    read -r -p "Type 'destroy-metabase-prod' to continue: " ans; [[ "$$ans" == "destroy-metabase-prod" ]] || { echo "Aborted." >&2; exit 1; }; \
	  fi; \
	  read -r -p "Apply to PROD? Type 'metabase-prod' to continue: " ans; [[ "$$ans" == "metabase-prod" ]] || { echo "Aborted." >&2; exit 1; }; \
	  if [[ "$$($(TF) output -raw pre_deploy_snapshot 2>/dev/null || echo true)" == "true" ]] && $(TF) output -raw rds_identifier >/dev/null 2>&1; then scripts/rds-snapshot.sh prod; fi; \
	fi
	$(TF) apply -input=false $(PLAN)
	@rm -f $(DIR)/$(PLAN)

ecr: check-env ## First deploy only: create KMS key and ECR repository so an image can be pushed
	$(TF) apply -input=false -target=module.stack.module.ecr

status: check-env ## Service, tasks, image, RDS and target health
	@REGION=$$($(TF) output -raw aws_region); \
	CLUSTER=$$($(TF) output -raw ecs_cluster_name); \
	SERVICE=$$($(TF) output -raw ecs_service_name); \
	DB=$$($(TF) output -raw rds_identifier); \
	TARGET_GROUP_ARN=$$($(TF) output -raw target_group_arn); \
	URL=$$($(TF) output -raw metabase_url); \
	VERSION=$$($(TF) output -raw metabase_version); \
	echo "URL:     $$URL"; \
	echo "Version: $$VERSION"; \
	aws ecs describe-services --region "$$REGION" --cluster "$$CLUSTER" --services "$$SERVICE" \
	  --query 'services[0].{status:status,desired:desiredCount,running:runningCount,pending:pendingCount,taskDefinition:taskDefinition,rollout:deployments[0].rolloutState}' --output table; \
	TASK_DEFINITION=$$(aws ecs describe-services --region "$$REGION" --cluster "$$CLUSTER" --services "$$SERVICE" --query 'services[0].taskDefinition' --output text); \
	if [[ -z "$$TASK_DEFINITION" || "$$TASK_DEFINITION" == "None" ]]; then \
	  echo "ECS service has no task definition: $$CLUSTER/$$SERVICE" >&2; exit 1; \
	fi; \
	aws ecs describe-task-definition --region "$$REGION" --task-definition "$$TASK_DEFINITION" \
	  --query 'taskDefinition.containerDefinitions[0].image' --output text | sed 's/^/Image:   /'; \
	aws rds describe-db-instances --region "$$REGION" --db-instance-identifier "$$DB" \
	  --query 'DBInstances[0].{status:DBInstanceStatus,class:DBInstanceClass,multiAZ:MultiAZ,engine:EngineVersion,deletionProtection:DeletionProtection}' --output table; \
	aws elbv2 describe-target-health --region "$$REGION" --target-group-arn "$$TARGET_GROUP_ARN" \
	  --query 'TargetHealthDescriptions[].{target:Target.Id,state:TargetHealth.State,reason:TargetHealth.Reason}' --output table

plan-destroy: check-env ## Preview and save a dev destruction plan; prod is blocked
	@if [[ "$(ENV)" == "prod" ]]; then \
	  echo "Refusing to destroy prod from the Makefile. See docs/deployment.md, 'Decommissioning production'." >&2; exit 1; \
	fi
	@test -f $(DIR)/terraform.tfvars || { echo "Missing $(DIR)/terraform.tfvars. Copy terraform.tfvars.example and fill it in." >&2; exit 1; }
	$(TF) plan -destroy -input=false -out=$(DESTROY_PLAN)

destroy: plan-destroy ## Preview, confirm and destroy dev resources including the database
	@read -r -p "Destroy ALL dev resources including the database? Type 'destroy-metabase-dev': " ans; [[ "$$ans" == "destroy-metabase-dev" ]] || { echo "Aborted." >&2; exit 1; }
	$(TF) apply -input=false $(DESTROY_PLAN)
	@rm -f $(DIR)/$(DESTROY_PLAN)
