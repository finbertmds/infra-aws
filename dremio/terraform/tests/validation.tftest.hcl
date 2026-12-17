# Input validation tests: every invalid value must be refused at plan time.
# Run from dremio/terraform: terraform init -backend=false && terraform test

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
      memory_size             = 65536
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
    account_id = "12345"
  }
  expect_failures = [var.account_id]
}

run "bad_name" {
  command = plan
  variables {
    name = "Dremio_Lab"
  }
  expect_failures = [var.name]
}

run "bad_environment" {
  command = plan
  variables {
    environment = "production"
  }
  expect_failures = [var.environment]
}

run "unpinned_image" {
  command = plan
  variables {
    dremio_image = "dremio/dremio-oss:latest"
  }
  expect_failures = [var.dremio_image]
}

run "memory_too_small" {
  command = plan
  variables {
    dremio_memory = { heap_mb = 1024, direct_mb = 4096 }
  }
  expect_failures = [var.dremio_memory]
}

run "public_client_cidr" {
  command = plan
  variables {
    client_ingress_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.client_ingress_cidrs]
}

run "bad_client_sg" {
  command = plan
  variables {
    client_ingress_security_group_ids = ["default"]
  }
  expect_failures = [var.client_ingress_security_group_ids]
}

run "bad_data_volume_iops" {
  command = plan
  variables {
    data_volume_iops = 2000
  }
  expect_failures = [var.data_volume_iops]
}

run "bad_data_volume_size" {
  command = plan
  variables {
    data_volume_gb = 10
  }
  expect_failures = [var.data_volume_gb]
}

run "bad_existing_subnet" {
  command = plan
  variables {
    existing_subnet_id = "my-subnet"
  }
  expect_failures = [var.existing_subnet_id]
}

run "bad_tidb_sg" {
  command = plan
  variables {
    tidb_security_group_id = "tidb"
  }
  expect_failures = [var.tidb_security_group_id]
}

run "bad_tidb_port" {
  command = plan
  variables {
    tidb_sql_port = 70000
  }
  expect_failures = [var.tidb_sql_port]
}

run "bad_bucket_name" {
  command = plan
  variables {
    s3_read_bucket_names = ["arn:aws:s3:::stg-s3-dremio"]
  }
  expect_failures = [var.s3_read_bucket_names]
}

run "session_too_short" {
  command = plan
  variables {
    session_duration_minutes = 5
  }
  expect_failures = [var.session_duration_minutes]
}

run "subnet_outside_vpc" {
  command = plan
  variables {
    vpc_cidr    = "10.43.0.0/16"
    subnet_cidr = "10.44.1.0/24"
  }
  expect_failures = [aws_subnet.public]
}
