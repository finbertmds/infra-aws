# Offline tests for the AWS infrastructure (mock provider, no AWS credentials).
# Run from dremio/terraform: terraform init -backend=false && terraform test

mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-northeast-1a", "ap-northeast-1b", "ap-northeast-1c"]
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
      default_vcpus           = 8
      supported_architectures = ["x86_64"]
    }
  }
}

variables {
  account_id = "123456789012"
}

run "default_dedicated_network" {
  command = apply

  # --- compute ---------------------------------------------------------------------
  assert {
    condition     = aws_instance.dremio.instance_type == "r6i.2xlarge" && aws_instance.dremio.ami == "ami-0123456789abcdef0"
    error_message = "Default node must be r6i.2xlarge on the AL2023 AMI from SSM."
  }

  assert {
    condition = (
      aws_instance.dremio.metadata_options[0].http_tokens == "required" &&
      aws_instance.dremio.metadata_options[0].http_put_response_hop_limit == 1
    )
    error_message = "IMDSv2 must be required with hop limit 1 (host networking needs no extra hop)."
  }

  assert {
    condition = alltrue([for d in aws_instance.dremio.root_block_device :
    d.encrypted && d.volume_type == "gp3" && d.volume_size == 30 && d.delete_on_termination])
    error_message = "Root volume must be an encrypted 30 GiB gp3 volume."
  }

  assert {
    condition     = length(aws_instance.dremio.ebs_block_device) == 0
    error_message = "The data volume must be a separate aws_ebs_volume, not an ebs_block_device."
  }

  assert {
    condition     = aws_instance.dremio.instance_initiated_shutdown_behavior == "stop" && aws_instance.dremio.associate_public_ip_address
    error_message = "OS shutdown must stop (not terminate) the node; the node needs a public IPv4 for outbound traffic."
  }

  # --- persistent data volume --------------------------------------------------------
  assert {
    condition = (
      aws_ebs_volume.data.encrypted && aws_ebs_volume.data.type == "gp3" && aws_ebs_volume.data.size == 100 &&
      aws_ebs_volume.data.iops == 3000 && aws_ebs_volume.data.throughput == 125 &&
      aws_ebs_volume.data.final_snapshot == false &&
      aws_ebs_volume.data.availability_zone == "ap-northeast-1a"
    )
    error_message = "Data volume must be encrypted gp3 100 GiB / 3000 IOPS / 125 MiB/s in the node's AZ, no final snapshot by default."
  }

  assert {
    condition     = aws_volume_attachment.data.device_name == "/dev/sdf" && aws_volume_attachment.data.stop_instance_before_detaching
    error_message = "Data volume must attach as /dev/sdf and stop the instance before detaching."
  }

  # --- network -----------------------------------------------------------------------
  assert {
    condition     = length(aws_vpc.lab) == 1 && aws_vpc.lab[0].cidr_block == "10.43.0.0/16" && aws_subnet.public[0].cidr_block == "10.43.1.0/24"
    error_message = "Default network must be a dedicated 10.43.0.0/16 VPC (no overlap with TiDB lab 10.42.0.0/16)."
  }

  assert {
    condition     = aws_subnet.public[0].availability_zone == "ap-northeast-1a" && !aws_subnet.public[0].map_public_ip_on_launch
    error_message = "Subnet must be in the first AZ and not auto-assign public IPs."
  }

  assert {
    condition     = aws_route.public_internet[0].destination_cidr_block == "0.0.0.0/0" && length(aws_vpc_endpoint.s3) == 1 && aws_vpc_endpoint.s3[0].vpc_endpoint_type == "Gateway"
    error_message = "Dedicated VPC needs an IGW default route and a free S3 gateway endpoint (no NAT Gateway)."
  }

  assert {
    condition     = length(aws_default_security_group.lab[0].ingress) == 0 && length(aws_default_security_group.lab[0].egress) == 0
    error_message = "Default security group must have no rules."
  }

  # --- security group ----------------------------------------------------------------
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.client) == 0 && length(aws_vpc_security_group_ingress_rule.tidb_from_dremio) == 0
    error_message = "By default the Dremio security group has no ingress at all and no TiDB rule is created."
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.all_ipv4.cidr_ipv4 == "0.0.0.0/0"
    error_message = "Outbound traffic must be allowed (SSM, Docker Hub, S3, TiDB)."
  }

  # --- IAM ---------------------------------------------------------------------------
  assert {
    condition     = jsondecode(aws_iam_role.node.assume_role_policy).Statement[0].Principal.Service == "ec2.amazonaws.com"
    error_message = "Node role must be assumable by EC2 only."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.node_ssm_core.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    error_message = "Node role needs AmazonSSMManagedInstanceCore for Session Manager."
  }

  assert {
    condition = toset(flatten([for st in jsondecode(aws_iam_role_policy.node_s3[0].policy).Statement : st.Action])) == toset([
      "s3:GetBucketLocation", "s3:ListAllMyBuckets", "s3:ListBucket", "s3:GetObject",
    ])
    error_message = "Node S3 policy must be read-only by default (Dremio documented read permissions)."
  }

  assert {
    condition = (
      contains(jsondecode(aws_iam_role_policy.node_s3[0].policy).Statement[2].Resource, "arn:aws:s3:::dremio-lab-src-123456789012-ap-northeast-1/*") &&
      !strcontains(aws_iam_role_policy.node_s3[0].policy, "glue:") && !strcontains(aws_iam_role_policy.node_s3[0].policy, "s3:*")
    )
    error_message = "S3 object read must be scoped to the lab bucket; no Glue and no s3:* wildcard."
  }

  # --- lab bucket --------------------------------------------------------------------
  assert {
    condition     = aws_s3_bucket.lab[0].bucket == "dremio-lab-src-123456789012-ap-northeast-1" && !aws_s3_bucket.lab[0].force_destroy
    error_message = "Lab bucket name or force_destroy default is wrong."
  }

  assert {
    condition = (
      aws_s3_bucket_public_access_block.lab[0].block_public_acls && aws_s3_bucket_public_access_block.lab[0].block_public_policy &&
      aws_s3_bucket_public_access_block.lab[0].ignore_public_acls && aws_s3_bucket_public_access_block.lab[0].restrict_public_buckets
    )
    error_message = "Lab bucket must block every kind of public access."
  }

  assert {
    condition     = one([for r in aws_s3_bucket_server_side_encryption_configuration.lab[0].rule : one(r.apply_server_side_encryption_by_default).sse_algorithm]) == "AES256"
    error_message = "Lab bucket must be encrypted."
  }

  assert {
    condition     = strcontains(aws_s3_bucket_policy.lab[0].policy, "aws:SecureTransport")
    error_message = "Lab bucket must deny non-TLS access."
  }

  # --- tags --------------------------------------------------------------------------
  assert {
    condition = (
      local.common_tags["Project"] == "dremio-lab" && local.common_tags["ManagedBy"] == "terraform" &&
      local.common_tags["SubSystem"] == "dremio" && local.common_tags["Environment"] == "lab" &&
      local.common_tags["DremioLabCluster"] == "dremio-lab"
    )
    error_message = "common_tags must contain Project, SubSystem, Environment, ManagedBy and DremioLabCluster."
  }

  assert {
    condition     = aws_instance.dremio.tags["Name"] == "dremio-lab-dremio-1" && aws_instance.dremio.tags["DremioLabCluster"] == "dremio-lab" && aws_ebs_volume.data.tags["DremioLabCluster"] == "dremio-lab"
    error_message = "Instance and data volume must carry Name and the DremioLabCluster tag (IAM conditions use it)."
  }

  # --- outputs -----------------------------------------------------------------------
  assert {
    condition     = output.lab_bucket_name == "dremio-lab-src-123456789012-ap-northeast-1" && output.tidb_ingress_rule_id == null
    error_message = "Outputs lab_bucket_name / tidb_ingress_rule_id are wrong."
  }

  assert {
    condition     = strcontains(output.ssm_tunnel_command, "AWS-StartPortForwardingSession") && strcontains(output.ssm_tunnel_command, "9047")
    error_message = "ssm_tunnel_command must forward the Web UI port 9047."
  }
}

run "client_ingress_from_private_sources" {
  command = apply

  variables {
    client_ingress_cidrs              = ["10.10.0.0/16"]
    client_ingress_security_group_ids = ["sg-0123456789abcdef0"]
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.client) == 6
    error_message = "One CIDR and one security group must open exactly 9047, 31010 and 32010 each."
  }

  assert {
    condition     = toset([for r in aws_vpc_security_group_ingress_rule.client : r.from_port]) == toset([9047, 31010, 32010])
    error_message = "Only Dremio client ports may be opened."
  }

  assert {
    condition = alltrue([for r in aws_vpc_security_group_ingress_rule.client :
    r.from_port == r.to_port && r.ip_protocol == "tcp" && (r.cidr_ipv4 == "10.10.0.0/16" || r.referenced_security_group_id == "sg-0123456789abcdef0")])
    error_message = "Client rules must be single TCP ports from the given sources only."
  }
}

run "no_s3_sources" {
  command = apply

  variables {
    create_lab_bucket = false
  }

  assert {
    condition     = length(aws_s3_bucket.lab) == 0 && length(aws_iam_role_policy.node_s3) == 0 && output.lab_bucket_name == null
    error_message = "Without buckets the node role must have no S3 policy at all."
  }
}

run "extra_buckets_and_lab_bucket_write" {
  command = apply

  variables {
    s3_read_bucket_names   = ["stg-s3-dremio"]
    lab_bucket_allow_write = true
  }

  assert {
    condition     = contains(output.s3_read_bucket_names, "stg-s3-dremio") && length(output.s3_read_bucket_names) == 2
    error_message = "Extra read buckets must be added next to the lab bucket."
  }

  assert {
    condition     = one([for st in jsondecode(aws_iam_role_policy.node_s3[0].policy).Statement : st.Resource if st.Sid == "DremioWriteLabBucket"]) == ["arn:aws:s3:::dremio-lab-src-123456789012-ap-northeast-1/*"]
    error_message = "The write statement must cover only the lab bucket objects."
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
      id     = "sg-0bbbbbbbbbbbbbbbb"
      vpc_id = "vpc-0cccccccccccccccc"
    }
  }

  assert {
    condition     = length(aws_vpc.lab) == 0 && length(aws_internet_gateway.lab) == 0 && length(aws_vpc_endpoint.s3) == 0
    error_message = "With existing_subnet_id no network resource may be created."
  }

  assert {
    condition     = aws_instance.dremio.subnet_id == "subnet-0aaaaaaaaaaaaaaaa" && aws_security_group.dremio.vpc_id == "vpc-0cccccccccccccccc"
    error_message = "Node and security group must use the existing subnet and its VPC."
  }

  assert {
    condition     = aws_ebs_volume.data.availability_zone == "ap-northeast-1b" && aws_instance.dremio.availability_zone == "ap-northeast-1b"
    error_message = "Node and data volume must be in the AZ of the existing subnet."
  }

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.tidb_from_dremio[0].security_group_id == "sg-0bbbbbbbbbbbbbbbb" &&
      aws_vpc_security_group_ingress_rule.tidb_from_dremio[0].referenced_security_group_id == aws_security_group.dremio.id &&
      aws_vpc_security_group_ingress_rule.tidb_from_dremio[0].from_port == 4000 &&
      aws_vpc_security_group_ingress_rule.tidb_from_dremio[0].to_port == 4000 &&
      aws_vpc_security_group_ingress_rule.tidb_from_dremio[0].cidr_ipv4 == null
    )
    error_message = "TiDB rule must open only TCP 4000 on the TiDB group, from the Dremio security group (no CIDR)."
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
      id                = "subnet-0aaaaaaaaaaaaaaaa"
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

  expect_failures = [aws_vpc_security_group_ingress_rule.tidb_from_dremio]
}

run "instance_with_8gb_is_refused" {
  command = plan

  variables {
    instance_type = "t3.large"
  }

  override_data {
    target = data.aws_ec2_instance_type.selected
    values = {
      memory_size             = 8192
      supported_architectures = ["x86_64"]
    }
  }

  expect_failures = [aws_instance.dremio]
}

run "arm_instance_is_refused" {
  command = plan

  variables {
    instance_type = "r7g.2xlarge"
  }

  override_data {
    target = data.aws_ec2_instance_type.selected
    values = {
      memory_size             = 65536
      supported_architectures = ["arm64"]
    }
  }

  expect_failures = [aws_instance.dremio]
}

run "private_dns_follows_the_instance" {
  command = apply

  assert {
    condition = (
      aws_route53_zone.service[0].name == "dremio.data-platform.internal" &&
      one(aws_route53_zone.service[0].vpc).vpc_id == aws_vpc.lab[0].id &&
      aws_route53_record.service[0].type == "A" && aws_route53_record.service[0].ttl == 60 &&
      aws_route53_record.service[0].records == toset([aws_instance.dremio.private_ip]) &&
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
      output.private_dns_zone_id == null
    )
    error_message = "Without private_dns_name no zone exists and callers fall back to the private IP."
  }
}

run "bad_private_dns_name" {
  command = plan

  variables {
    private_dns_name = "http://dremio"
  }

  expect_failures = [var.private_dns_name]
}
