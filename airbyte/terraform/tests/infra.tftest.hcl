# Offline tests for the Airbyte lab infrastructure (mock provider, no AWS credentials).
# Run from airbyte/terraform: terraform init -backend=false && terraform test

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
      memory_size             = 16384
      default_vcpus           = 4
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
    condition     = aws_instance.airbyte.instance_type == "m6i.xlarge" && aws_instance.airbyte.ami == "ami-0123456789abcdef0"
    error_message = "Default node must be m6i.xlarge on the AL2023 AMI from SSM."
  }

  assert {
    condition = (
      aws_instance.airbyte.metadata_options[0].http_tokens == "required" &&
      aws_instance.airbyte.metadata_options[0].http_put_response_hop_limit == 3
    )
    error_message = "IMDSv2 must be required; hop limit 3 lets pods inside kind use the instance profile."
  }

  assert {
    condition     = alltrue([for d in aws_instance.airbyte.root_block_device : d.encrypted && d.volume_type == "gp3" && d.volume_size == 30])
    error_message = "Root volume must be an encrypted 30 GiB gp3 volume."
  }

  assert {
    condition = (
      aws_ebs_volume.data.encrypted && aws_ebs_volume.data.type == "gp3" && aws_ebs_volume.data.size == 100 &&
      aws_ebs_volume.data.availability_zone == "ap-northeast-1a" && !aws_ebs_volume.data.final_snapshot
    )
    error_message = "Data volume must be an encrypted gp3 100 GiB volume in the node's AZ."
  }

  assert {
    condition     = aws_volume_attachment.data.device_name == "/dev/sdf" && aws_volume_attachment.data.stop_instance_before_detaching
    error_message = "Data volume must attach as /dev/sdf and stop the instance before detaching."
  }

  assert {
    condition     = length(aws_vpc.lab) == 1 && aws_vpc.lab[0].cidr_block == "10.44.0.0/16" && length(aws_vpc_endpoint.s3) == 1
    error_message = "Default network must be a dedicated 10.44.0.0/16 VPC with an S3 gateway endpoint."
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.client) == 0 && length(aws_vpc_security_group_ingress_rule.tidb_from_airbyte) == 0
    error_message = "By default the Airbyte security group has no ingress and no TiDB rule exists."
  }

  assert {
    condition = (
      aws_s3_bucket.lab["state_logs"].bucket == "airbyte-lab-state-logs-123456789012-ap-northeast-1" &&
      aws_s3_bucket.lab["destination"].bucket == "airbyte-lab-destination-123456789012-ap-northeast-1" &&
      !aws_s3_bucket.lab["state_logs"].force_destroy
    )
    error_message = "State/logs and destination buckets are named <name>-<purpose>-<account>-<region> and keep objects on destroy."
  }

  assert {
    condition = alltrue([for k, v in aws_s3_bucket_public_access_block.lab :
    v.block_public_acls && v.block_public_policy && v.ignore_public_acls && v.restrict_public_buckets])
    error_message = "Every bucket must block public access."
  }

  assert {
    condition = alltrue([for k, v in aws_s3_bucket_server_side_encryption_configuration.lab :
    one([for r in v.rule : one(r.apply_server_side_encryption_by_default).sse_algorithm]) == "AES256"])
    error_message = "Every bucket must be encrypted."
  }

  assert {
    condition = (
      one([for r in aws_s3_bucket_lifecycle_configuration.lab["state_logs"].rule : one(r.expiration).days]) == 365 &&
      one([for r in aws_s3_bucket_lifecycle_configuration.lab["state_logs"].rule : one(r.transition).days]) == 90 &&
      one([for r in aws_s3_bucket_lifecycle_configuration.lab["destination"].rule : one(r.transition).days]) == 30 &&
      length(one([for r in aws_s3_bucket_lifecycle_configuration.lab["destination"].rule : r.expiration])) == 0
    )
    error_message = "Lifecycle rules must follow the detail design: logs 90d->IA, 365d delete; destination 30d->IA."
  }

  assert {
    condition     = alltrue([for p in aws_s3_bucket_policy.lab : strcontains(p.policy, "aws:SecureTransport") && length(jsondecode(p.policy).Statement) == 1])
    error_message = "Every bucket must deny non-TLS access and, by default, grant nothing."
  }

  assert {
    condition     = length(aws_iam_role.credentials_reader) == 0 && output.credentials_reader_role_arn == null
    error_message = "Cross-account access must be off by default."
  }

  assert {
    condition = (
      contains(flatten([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Action if st.Sid == "OwnCredentialsParameters"]), "ssm:PutParameter") &&
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Resource if st.Sid == "OwnCredentialsParameters"]) == "arn:aws:ssm:ap-northeast-1:123456789012:parameter/airbyte-lab/airbyte-lab/credentials/*"
    )
    error_message = "The node may write only its own credentials parameters."
  }

  assert {
    condition = (
      !strcontains(aws_iam_role_policy.node.policy, "s3:*") && !strcontains(aws_iam_role_policy.node.policy, "\"Resource\":\"*\"") &&
      length([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st if startswith(st.Sid, "Source")]) == 0
    )
    error_message = "Node policy must not use wildcards; no source-bucket statements without source buckets."
  }

  assert {
    condition = (
      local.common_tags["Project"] == "airbyte-lab" && local.common_tags["SubSystem"] == "airbyte" &&
      local.common_tags["AirbyteLabCluster"] == "airbyte-lab" && aws_instance.airbyte.tags["AirbyteLabCluster"] == "airbyte-lab"
    )
    error_message = "Tags Project, SubSystem and AirbyteLabCluster are wrong."
  }

  assert {
    condition     = output.airbyte_api_url == "http://airbyte.data-platform.internal:8000/api/public/v1" && output.credentials_parameter_prefix == "/airbyte-lab/airbyte-lab/credentials"
    error_message = "airbyte_api_url / credentials_parameter_prefix outputs (consumed by the airflow stack) are wrong."
  }
}

run "client_cidr_and_source_buckets" {
  command = apply

  variables {
    client_ingress_cidrs   = ["10.10.0.0/16"]
    s3_source_bucket_names = ["stg-s3-dremio"]
  }

  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.client) == 1 &&
      aws_vpc_security_group_ingress_rule.client["10.10.0.0/16"].from_port == 8000 &&
      aws_vpc_security_group_ingress_rule.client["10.10.0.0/16"].to_port == 8000
    )
    error_message = "A client CIDR opens only the Airbyte port."
  }

  assert {
    condition = (
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Resource if st.Sid == "SourceBucketsRead"]) == ["arn:aws:s3:::stg-s3-dremio/*"] &&
      one([for st in jsondecode(aws_iam_role_policy.node.policy).Statement : st.Action if st.Sid == "SourceBucketsRead"]) == ["s3:GetObject"]
    )
    error_message = "Source buckets must be read-only."
  }
}

run "existing_tidb_lab_subnet_with_tidb_rule" {
  command = apply

  variables {
    existing_subnet_id     = "subnet-0aaaaaaaaaaaaaaaa"
    tidb_security_group_id = "sg-0bbbbbbbbbbbbbbbb"
  }

  override_data {
    target = data.aws_subnet.existing
    values = {
      id                = "subnet-0aaaaaaaaaaaaaaaa"
      vpc_id            = "vpc-0cccccccccccccccc"
      availability_zone = "ap-northeast-1b"
    }
  }

  override_data {
    target = data.aws_security_group.tidb
    values = {
      vpc_id = "vpc-0cccccccccccccccc"
    }
  }

  assert {
    condition     = length(aws_vpc.lab) == 0 && aws_instance.airbyte.subnet_id == "subnet-0aaaaaaaaaaaaaaaa" && aws_ebs_volume.data.availability_zone == "ap-northeast-1b"
    error_message = "With existing_subnet_id no network is created and node/volume use the subnet's AZ."
  }

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.tidb_from_airbyte[0].security_group_id == "sg-0bbbbbbbbbbbbbbbb" &&
      aws_vpc_security_group_ingress_rule.tidb_from_airbyte[0].referenced_security_group_id == aws_security_group.airbyte.id &&
      aws_vpc_security_group_ingress_rule.tidb_from_airbyte[0].from_port == 4000 &&
      aws_vpc_security_group_ingress_rule.tidb_from_airbyte[0].cidr_ipv4 == null
    )
    error_message = "TiDB rule must open only TCP 4000 from the Airbyte security group."
  }
}

run "tidb_security_group_in_other_vpc_is_refused" {
  command = plan

  variables {
    existing_subnet_id     = "subnet-0aaaaaaaaaaaaaaaa"
    tidb_security_group_id = "sg-0bbbbbbbbbbbbbbbb"
  }

  override_data {
    target = data.aws_subnet.existing
    values = {
      vpc_id            = "vpc-0cccccccccccccccc"
      availability_zone = "ap-northeast-1b"
    }
  }

  override_data {
    target = data.aws_security_group.tidb
    values = {
      vpc_id = "vpc-0dddddddddddddddd"
    }
  }

  expect_failures = [aws_vpc_security_group_ingress_rule.tidb_from_airbyte]
}

run "two_vcpu_needs_low_resource_mode" {
  command = plan

  variables {
    instance_type = "m6i.large"
  }

  override_data {
    target = data.aws_ec2_instance_type.selected
    values = {
      memory_size             = 8192
      default_vcpus           = 2
      supported_architectures = ["x86_64"]
    }
  }

  expect_failures = [aws_instance.airbyte]
}

run "two_vcpu_with_low_resource_mode_is_accepted" {
  command = plan

  variables {
    instance_type     = "m6i.large"
    low_resource_mode = true
  }

  override_data {
    target = data.aws_ec2_instance_type.selected
    values = {
      memory_size             = 8192
      default_vcpus           = 2
      supported_architectures = ["x86_64"]
    }
  }

  assert {
    condition     = strcontains(local.bootstrap_user_data, "LOW_RESOURCE_MODE=\"true\"")
    error_message = "low_resource_mode must reach the bootstrap."
  }
}

run "four_gib_is_refused" {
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

  expect_failures = [aws_instance.airbyte]
}

run "cross_account_readers" {
  command = apply

  variables {
    destination_reader_role_arns = ["arn:aws:iam::210987654321:role/airflow-lab-node", "arn:aws:iam::210987654321:role/dremio-lab-node"]
    credentials_reader_role_arns = ["arn:aws:iam::210987654321:role/airflow-lab-node"]
  }

  assert {
    condition = (
      length(jsondecode(aws_s3_bucket_policy.lab["state_logs"].policy).Statement) == 1 &&
      toset(flatten([for st in jsondecode(aws_s3_bucket_policy.lab["destination"].policy).Statement : st.Action if st.Effect == "Allow"])) == toset(["s3:ListBucket", "s3:GetBucketLocation", "s3:GetObject"]) &&
      alltrue([for st in jsondecode(aws_s3_bucket_policy.lab["destination"].policy).Statement :
      st.Principal.AWS == ["arn:aws:iam::210987654321:root"] && length(st.Condition.ArnEquals["aws:PrincipalArn"]) == 2 if st.Effect == "Allow"])
    )
    error_message = "Listed roles may only read the destination bucket; the state/logs bucket stays closed."
  }

  assert {
    condition = (
      jsondecode(aws_iam_role.credentials_reader[0].assume_role_policy).Statement[0].Condition.ArnEquals["aws:PrincipalArn"] == ["arn:aws:iam::210987654321:role/airflow-lab-node"] &&
      jsondecode(aws_iam_role_policy.credentials_reader[0].policy).Statement[0].Resource == [
        "arn:aws:ssm:ap-northeast-1:123456789012:parameter/airbyte-lab/airbyte-lab/credentials/client-id",
        "arn:aws:ssm:ap-northeast-1:123456789012:parameter/airbyte-lab/airbyte-lab/credentials/client-secret",
      ]
    )
    error_message = "Only the Airflow role may assume the reader, and only client-id/client-secret are readable."
  }
}

run "wildcard_reader_is_refused" {
  command = plan

  variables {
    destination_reader_role_arns = ["arn:aws:iam::210987654321:role/*"]
    credentials_reader_role_arns = ["210987654321"]
  }

  expect_failures = [var.destination_reader_role_arns, var.credentials_reader_role_arns]
}

run "private_dns_follows_the_instance" {
  command = apply

  assert {
    condition = (
      aws_route53_zone.service[0].name == "airbyte.data-platform.internal" &&
      one(aws_route53_zone.service[0].vpc).vpc_id == aws_vpc.lab[0].id &&
      aws_route53_record.service[0].type == "A" && aws_route53_record.service[0].ttl == 60 &&
      aws_route53_record.service[0].records == toset([aws_instance.airbyte.private_ip]) &&
      output.private_dns_zone_id == aws_route53_zone.service[0].zone_id
    )
    error_message = "The private name must resolve to the current private IP of the node, in this VPC."
  }
}

run "private_dns_can_be_disabled" {
  command = apply

  variables {
    private_dns_name = null
  }

  assert {
    condition = (
      length(aws_route53_zone.service) == 0 && length(aws_route53_record.service) == 0 &&
      output.private_dns_zone_id == null &&
      output.airbyte_api_url == "http://${aws_instance.airbyte.private_ip}:8000/api/public/v1"
    )
    error_message = "Without private_dns_name no zone exists and callers fall back to the private IP."
  }
}

run "bad_private_dns_name" {
  command = plan

  variables {
    private_dns_name = "http://airbyte"
  }

  expect_failures = [var.private_dns_name]
}
