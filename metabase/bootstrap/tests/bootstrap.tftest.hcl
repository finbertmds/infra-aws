# Offline plans use mocked AWS responses and never change an AWS account.
mock_provider "aws" {
  source          = "../tests/mocks"
  override_during = plan
}

variables {
  allowed_account_ids = ["111111111111"]
  environments        = ["dev", "prod"]
  owner               = "test"
}

run "bootstrap_with_local_state" {
  command = plan

  assert {
    condition     = toset(keys(output.deploy_role_arns)) == toset(["dev", "prod"])
    error_message = "Bootstrap must keep deployment roles for both environments."
  }

  assert {
    condition     = length(aws_iam_role.plan) == 1 && length(aws_iam_role.breakglass) == 0
    error_message = "The optional plan role and break-glass defaults must be preserved."
  }
}

run "dev_only_uses_existing_oidc_provider" {
  command = plan

  variables {
    environments                = ["dev"]
    create_github_oidc_provider = false
  }

  assert {
    condition     = toset(keys(output.deploy_role_arns)) == toset(["dev"])
    error_message = "The dev-only account must not create prod deployment roles."
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.github) == 0 && length(aws_iam_role.plan) == 0
    error_message = "An existing OIDC provider must not be recreated and dev needs no prod plan role."
  }
}
