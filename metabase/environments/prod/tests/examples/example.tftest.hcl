mock_provider "cloudflare" {
  source          = "../../tests/cloudflare_mocks"
  override_during = plan
}

# Plans terraform.tfvars.example offline to prove the sample matches the declared variables
# and passes every validation and guardrail. Run through scripts/check-env-config.sh:
#   terraform test -test-directory=tests/examples -var-file=terraform.tfvars.example

mock_provider "aws" {
  source          = "../../tests/mocks"
  override_during = plan
}

mock_provider "random" {
  override_during = plan
}

run "example_tfvars_plans" {
  command = plan

  assert {
    condition     = output.environment == "prod"
    error_message = "terraform.tfvars.example must target prod."
  }
}
