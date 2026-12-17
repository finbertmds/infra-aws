# Input validation tests: every invalid value must be refused at plan time.

mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-southeast-2a"]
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
      memory_size             = 8192
      default_vcpus           = 2
      supported_architectures = ["x86_64"]
    }
  }
}

variables {
  account_id = "123456789012"
}

run "airflow2_is_refused" {
  command = plan
  variables {
    airflow_version = "2.9.3"
  }
  expect_failures = [var.airflow_version]
}

run "unpinned_image" {
  command = plan
  variables {
    airflow_image = "apache/airflow:latest"
  }
  expect_failures = [var.airflow_image]
}

run "unpinned_postgres" {
  command = plan
  variables {
    postgres_image = "postgres:16"
  }
  expect_failures = [var.postgres_image]
}

run "unpinned_requirement" {
  command = plan
  variables {
    extra_pip_requirements = ["apache-airflow-providers-airbyte>=5"]
  }
  expect_failures = [var.extra_pip_requirements]
}

run "bad_python" {
  command = plan
  variables {
    python_version = "3.9"
  }
  expect_failures = [var.python_version]
}

run "bad_compose_sha" {
  command = plan
  variables {
    compose_sha256 = "abc"
  }
  expect_failures = [var.compose_sha256]
}

run "bad_airbyte_url" {
  command = plan
  variables {
    airbyte_api_url = "10.42.1.20:8000"
  }
  expect_failures = [var.airbyte_api_url]
}

run "bad_airbyte_prefix" {
  command = plan
  variables {
    airbyte_credentials_parameter_prefix = "airbyte-lab/credentials/"
  }
  expect_failures = [var.airbyte_credentials_parameter_prefix]
}

run "bad_concurrency" {
  command = plan
  variables {
    celery_worker_concurrency = 0
  }
  expect_failures = [var.celery_worker_concurrency]
}

run "bad_dremio_sg" {
  command = plan
  variables {
    dremio_security_group_id = "dremio"
  }
  expect_failures = [var.dremio_security_group_id]
}

run "bad_drain" {
  command = plan
  variables {
    task_drain_seconds = 5000
  }
  expect_failures = [var.task_drain_seconds]
}
