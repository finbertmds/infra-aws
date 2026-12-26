# Offline tests for the Airflow lab infrastructure (mock provider, no AWS credentials).
# Run from airflow/terraform: terraform init -backend=false && terraform test

mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-northeast-1a", "ap-northeast-1b"]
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

run "default_dedicated_network" {
  command = apply

  assert {
    condition     = aws_instance.airflow.instance_type == "m6i.large" && aws_instance.airflow.metadata_options[0].http_tokens == "required" && aws_instance.airflow.metadata_options[0].http_put_response_hop_limit == 2
    error_message = "Default node must be m6i.large with IMDSv2 required and hop limit 2 (containers on the Compose bridge)."
  }

  assert {
    condition = (
      alltrue([for d in aws_instance.airflow.root_block_device : d.encrypted && d.volume_type == "gp3"]) &&
      aws_ebs_volume.data.encrypted && aws_ebs_volume.data.size == 30 && aws_ebs_volume.data.type == "gp3" &&
      aws_volume_attachment.data.stop_instance_before_detaching
    )
    error_message = "Root and data volumes must be encrypted gp3; the 30 GiB data volume detaches only after a stop."
  }

  assert {
    condition     = length(aws_vpc.lab) == 1 && aws_vpc.lab[0].cidr_block == "10.45.0.0/16"
    error_message = "Default network must be a dedicated 10.45.0.0/16 VPC."
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.integration) == 0
    error_message = "Without integration variables no rule may be added to other security groups."
  }

  assert {
    condition = (
      aws_s3_bucket.lab["dags"].bucket == "airflow-lab-dags-123456789012-ap-northeast-1" &&
      aws_s3_bucket.lab["logs"].bucket == "airflow-lab-logs-123456789012-ap-northeast-1" &&
      alltrue([for v in aws_s3_bucket_versioning.lab : v.versioning_configuration[0].status == "Enabled"])
    )
    error_message = "DAG and log buckets must exist with versioning enabled (detail design 6.5)."
  }

  assert {
    condition = (
      one([for r in aws_s3_bucket_lifecycle_configuration.logs.rule : one(r.transition).storage_class]) == "GLACIER" &&
      one([for r in aws_s3_bucket_lifecycle_configuration.logs.rule : one(r.transition).days]) == 90 &&
      one([for r in aws_s3_bucket_lifecycle_configuration.logs.rule : one(r.expiration).days]) == 365
    )
    error_message = "Log bucket lifecycle must follow the detail design: 90 days -> Glacier, 365 days -> delete."
  }

  assert {
    condition = alltrue([for v in aws_s3_bucket_public_access_block.lab :
    v.block_public_acls && v.block_public_policy && v.ignore_public_acls && v.restrict_public_buckets])
    error_message = "Buckets must block public access."
  }

  assert {
    condition = (
      contains(keys(aws_s3_object.dag), "airbyte_sync.py") &&
      contains(keys(aws_s3_object.dag), "health_check.py") &&
      contains(keys(aws_s3_object.dag), "lab_common/airbyte_jobs.py") &&
      aws_s3_object.dag["airbyte_sync.py"].key == "dags/airbyte_sync.py" &&
      aws_s3_object.airflowignore.key == "dags/.airflowignore"
    )
    error_message = "Sample DAGs, their helper package and .airflowignore must be deployed under dags/."
  }

  assert {
    condition = (
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Action if st.Sid == "DagObjectsRead"]) == ["s3:GetObject"] &&
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Resource if st.Sid == "OwnSecretsParameters"]) == ["arn:aws:ssm:ap-northeast-1:123456789012:parameter/airflow-lab/airflow-lab/secrets/*"] &&
      length([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st if st.Sid == "ReadAirbyteClientCredentials"]) == 0 &&
      !strcontains(aws_iam_role_policy.node.policy, "s3:*")
    )
    error_message = "Node policy: DAGs read-only, secrets limited to its own path, no Airbyte access without configuration."
  }

  assert {
    condition     = local.common_tags["Project"] == "airflow-lab" && local.common_tags["SubSystem"] == "airflow" && aws_instance.airflow.tags["AirflowLabCluster"] == "airflow-lab"
    error_message = "Tags Project, SubSystem and AirflowLabCluster are wrong."
  }
}

run "shared_subnet_with_airbyte_tidb_dremio" {
  command = apply

  variables {
    existing_subnet_id                   = "subnet-0aaaaaaaaaaaaaaaa"
    airbyte_security_group_id            = "sg-0aaaaaaaaaaaaaaab"
    tidb_security_group_id               = "sg-0aaaaaaaaaaaaaaac"
    dremio_security_group_id             = "sg-0aaaaaaaaaaaaaaad"
    airbyte_api_url                      = "http://10.42.1.20:8000/api/public/v1"
    airbyte_credentials_parameter_prefix = "/airbyte-lab/airbyte-lab/credentials"
    validation_s3_bucket_names           = ["airbyte-lab-destination-123456789012-ap-northeast-1"]
  }

  override_data {
    target = data.aws_subnet.existing
    values = {
      id                = "subnet-0aaaaaaaaaaaaaaaa"
      vpc_id            = "vpc-0cccccccccccccccc"
      availability_zone = "ap-northeast-1a"
    }
  }

  override_data {
    target = data.aws_security_group.integration
    values = {
      vpc_id = "vpc-0cccccccccccccccc"
    }
  }

  assert {
    condition     = length(aws_vpc.lab) == 0 && aws_instance.airflow.subnet_id == "subnet-0aaaaaaaaaaaaaaaa"
    error_message = "With existing_subnet_id Airflow must join the shared subnet and create no VPC."
  }

  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.integration) == 4 &&
      aws_vpc_security_group_ingress_rule.integration["airbyte"].security_group_id == "sg-0aaaaaaaaaaaaaaab" &&
      aws_vpc_security_group_ingress_rule.integration["airbyte"].from_port == 8000 &&
      aws_vpc_security_group_ingress_rule.integration["tidb"].from_port == 4000 &&
      aws_vpc_security_group_ingress_rule.integration["dremio-rest"].from_port == 9047 &&
      aws_vpc_security_group_ingress_rule.integration["dremio-flight"].from_port == 32010 &&
      alltrue([for r in aws_vpc_security_group_ingress_rule.integration : r.referenced_security_group_id == aws_security_group.airflow.id && r.cidr_ipv4 == null])
    )
    error_message = "Integration rules must open exactly Airbyte 8000, TiDB 4000 and Dremio 9047/32010 from the Airflow security group."
  }

  assert {
    condition = (
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Resource if st.Sid == "ReadAirbyteClientCredentials"]) == [
        "arn:aws:ssm:ap-northeast-1:123456789012:parameter/airbyte-lab/airbyte-lab/credentials/client-id",
        "arn:aws:ssm:ap-northeast-1:123456789012:parameter/airbyte-lab/airbyte-lab/credentials/client-secret",
      ] &&
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Action if st.Sid == "ValidationObjectsRead"]) == ["s3:GetObject"]
    )
    error_message = "Airflow may read only the Airbyte client-id/client-secret (not the admin password) and validation buckets read-only."
  }

  assert {
    condition = (
      strcontains(local.compose_env, "AIRFLOW_LAB_AIRBYTE_API_URL=http://10.42.1.20:8000/api/public/v1") &&
      strcontains(local.compose_env, "AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX=/airbyte-lab/airbyte-lab/credentials")
    )
    error_message = "Airbyte integration settings must reach the node configuration."
  }
}

run "integration_group_in_other_vpc_is_refused" {
  command = plan

  variables {
    existing_subnet_id        = "subnet-0aaaaaaaaaaaaaaaa"
    airbyte_security_group_id = "sg-0aaaaaaaaaaaaaaab"
  }

  override_data {
    target = data.aws_subnet.existing
    values = {
      vpc_id            = "vpc-0cccccccccccccccc"
      availability_zone = "ap-northeast-1a"
    }
  }

  override_data {
    target = data.aws_security_group.integration
    values = {
      vpc_id = "vpc-0dddddddddddddddd"
    }
  }

  expect_failures = [aws_vpc_security_group_ingress_rule.integration]
}

run "four_gib_instance_is_refused" {
  command = plan

  variables {
    instance_type = "t3.medium"
  }

  override_data {
    target = data.aws_ec2_instance_type.selected
    values = {
      memory_size             = 4096
      default_vcpus           = 2
      supported_architectures = ["x86_64"]
    }
  }

  expect_failures = [aws_instance.airflow]
}

run "image_tag_must_match_version" {
  command = plan

  variables {
    airflow_version = "3.4.1"
  }

  expect_failures = [aws_instance.airflow]
}

run "airbyte_in_another_account" {
  command = apply

  variables {
    airbyte_api_url                      = "http://10.44.1.20:8000/api/public/v1"
    airbyte_credentials_parameter_prefix = "/airbyte-lab/airbyte-lab/credentials"
    airbyte_credentials_role_arn         = "arn:aws:iam::210987654321:role/airbyte-lab-credentials-reader"
  }

  assert {
    condition = (
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Resource if st.Sid == "AssumeAirbyteCredentialsReader"]) == ["arn:aws:iam::210987654321:role/airbyte-lab-credentials-reader"] &&
      length([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st if st.Sid == "ReadAirbyteClientCredentials"]) == 0 &&
      strcontains(local.compose_env, "AIRFLOW_LAB_AIRBYTE_CREDENTIALS_ROLE_ARN=arn:aws:iam::210987654321:role/airbyte-lab-credentials-reader")
    )
    error_message = "With a role ARN the node assumes that role instead of reading local parameters."
  }
}

run "credentials_role_needs_prefix" {
  command = plan

  variables {
    airbyte_credentials_role_arn = "arn:aws:iam::210987654321:role/airbyte-lab-credentials-reader"
  }

  expect_failures = [var.airbyte_credentials_role_arn]
}
