# Input validation tests: every invalid value must be refused at plan time.

mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-northeast-1a"]
    }
  }

  override_data {
    target = data.aws_ssm_parameter.al2023_ami
    values = {
      value          = "ami-0123456789abcdef0"
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  override_data {
    target = data.aws_ec2_instance_type.selected
    values = {
      memory_size             = 16384
      default_vcpus           = 4
      supported_architectures = ["x86_64"]
    }
  }
}

variables {
  account_id = "123456789012"
}

run "bad_account_id" {
  command = plan
  variables {
    account_id = "abc"
  }
  expect_failures = [var.account_id]
}

run "bad_chart_version_v1" {
  command = plan
  variables {
    airbyte_chart_version = "1.8.5"
  }
  expect_failures = [var.airbyte_chart_version]
}

run "bad_abctl_version" {
  command = plan
  variables {
    abctl_version = "latest"
  }
  expect_failures = [var.abctl_version]
}

run "bad_abctl_sha" {
  command = plan
  variables {
    abctl_sha256 = "deadbeef"
  }
  expect_failures = [var.abctl_sha256]
}

run "privileged_port" {
  command = plan
  variables {
    airbyte_port = 80
  }
  expect_failures = [var.airbyte_port]
}

run "too_many_sync_workers" {
  command = plan
  variables {
    max_sync_workers = 0
  }
  expect_failures = [var.max_sync_workers]
}

run "public_client_cidr" {
  command = plan
  variables {
    client_ingress_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.client_ingress_cidrs]
}

run "small_data_volume" {
  command = plan
  variables {
    data_volume_gb = 20
  }
  expect_failures = [var.data_volume_gb]
}

run "bad_source_bucket" {
  command = plan
  variables {
    s3_source_bucket_names = ["s3://bucket"]
  }
  expect_failures = [var.s3_source_bucket_names]
}

run "bad_existing_subnet" {
  command = plan
  variables {
    existing_subnet_id = "tidb-subnet"
  }
  expect_failures = [var.existing_subnet_id]
}

run "bad_drain" {
  command = plan
  variables {
    sync_drain_seconds = -1
  }
  expect_failures = [var.sync_drain_seconds]
}

run "bad_ingress_host" {
  command = plan
  variables {
    airbyte_ingress_host = "http://airbyte.local:8000"
  }
  expect_failures = [var.airbyte_ingress_host]
}

run "reject_invalid_admin_email" {
  command = plan
  variables {
    admin_email = "admin\"@example.com"
  }
  expect_failures = [var.admin_email]
}
