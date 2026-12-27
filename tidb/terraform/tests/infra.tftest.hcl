# Offline tests for the AWS infrastructure part (mock provider, no AWS credentials).
# Run: terraform init -backend=false && terraform test

mock_provider "cloudflare" {}
mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names = ["ap-northeast-1a", "ap-northeast-1b", "ap-northeast-1c"]
    }
  }

  override_data {
    target = data.aws_ssm_parameter.ubuntu_ami
    values = {
      value          = "ami-0123456789abcdef0"
      insecure_value = "ami-0123456789abcdef0"
    }
  }
}

variables {
  account_id = "123456789012"
}

run "default_three_nodes" {
  command = plan

  assert {
    condition     = var.region == "ap-northeast-1"
    error_message = "Default region must be Tokyo (ap-northeast-1)."
  }

  assert {
    condition     = toset(keys(aws_instance.node)) == toset(["pd-1", "tikv-1", "tidb-1"])
    error_message = "Default roles must create exactly pd-1, tikv-1 and tidb-1."
  }

  assert {
    condition = (
      aws_instance.node["pd-1"].instance_type == "t3.medium" &&
      aws_instance.node["tikv-1"].instance_type == "t3.xlarge" &&
      aws_instance.node["tidb-1"].instance_type == "t3.large"
    )
    error_message = "Default instance types must be t3.medium (pd), t3.xlarge (tikv), t3.large (tidb)."
  }

  assert {
    condition     = local.control_node_key == "tidb-1" && contains(keys(local.nodes), local.control_node_key)
    error_message = "Control node tidb-1 must exist."
  }

  assert {
    condition     = alltrue([for n in aws_instance.node : n.ami == "ami-0123456789abcdef0"])
    error_message = "Nodes must use the Ubuntu AMI from SSM when ami_id is null."
  }

  assert {
    condition     = aws_subnet.public.availability_zone == "ap-northeast-1a" && aws_subnet.public.map_public_ip_on_launch
    error_message = "Subnet must be public and in the first available AZ."
  }

  assert {
    condition = alltrue([for n in aws_instance.node :
      alltrue([for d in n.root_block_device : d.encrypted && d.volume_type == "gp3"]) &&
      alltrue([for d in n.ebs_block_device : d.encrypted && d.volume_type == "gp3" && d.device_name == "/dev/sdf"]) &&
      length(n.ebs_block_device) == 1
    ])
    error_message = "Root and data volumes must be encrypted gp3; data volume at /dev/sdf."
  }

  assert {
    condition     = one(aws_instance.node["tikv-1"].ebs_block_device).volume_size == 100
    error_message = "TiKV data volume must default to 100 GiB."
  }

  assert {
    condition = alltrue([for n in aws_instance.node :
      n.metadata_options[0].http_tokens == "required" && n.metadata_options[0].http_put_response_hop_limit == 1
    ])
    error_message = "IMDSv2 must be required with hop limit 1."
  }

  assert {
    condition = alltrue([for k, n in aws_instance.node :
      n.tags["Name"] == "tidb-lab-${k}" && n.tags["NodeKey"] == k && n.tags["TidbLabCluster"] == "tidb-lab" && n.tags["Role"] == local.nodes[k].role
    ])
    error_message = "Instance tags Name, Role, NodeKey and TidbLabCluster are wrong."
  }

  assert {
    condition = alltrue([for r in aws_vpc_security_group_ingress_rule.cluster_self :
      r.cidr_ipv4 == null && r.cidr_ipv6 == null && r.prefix_list_id == null
    ])
    error_message = "Security group ingress must not use CIDR or prefix-list sources."
  }

  assert {
    condition     = contains([for r in aws_vpc_security_group_ingress_rule.cluster_self : r.from_port], 4000)
    error_message = "TiDB SQL port 4000 must be open between nodes."
  }

  assert {
    condition     = length(aws_default_security_group.lab.ingress) == 0 && length(aws_default_security_group.lab.egress) == 0
    error_message = "Default security group must have no rules."
  }

  assert {
    condition     = local.common_tags["Project"] == "tidb-lab" && local.common_tags["ManagedBy"] == "terraform" && local.common_tags["TidbLabCluster"] == "tidb-lab"
    error_message = "common_tags must contain Project, ManagedBy and TidbLabCluster."
  }

  assert {
    condition     = jsondecode(aws_iam_role.node.assume_role_policy).Statement[0].Principal.Service == "ec2.amazonaws.com"
    error_message = "Node role must be assumable by EC2 only."
  }
}

run "scale_out_with_tiflash_tiproxy" {
  command = plan

  variables {
    roles = {
      pd      = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
      tikv    = { count = 3, instance_type = "t3.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
      tidb    = { count = 1, instance_type = "t3.large", root_volume_gb = 20, data_volume_gb = 20 }
      tiflash = { count = 1, instance_type = "r5.xlarge", root_volume_gb = 20, data_volume_gb = 100, data_iops = 4000, data_throughput = 250 }
      tiproxy = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
    }
    # 3 TiKV: keep check "tikv_replicas" in tidb.tf satisfied.
    pd_max_replicas = 3
  }

  assert {
    condition     = toset(keys(aws_instance.node)) == toset(["pd-1", "tikv-1", "tikv-2", "tikv-3", "tidb-1", "tiflash-1", "tiproxy-1"])
    error_message = "Scale-out keys are wrong."
  }

  assert {
    condition     = local.nodes["tikv-3"].index == 3 && local.nodes["tikv-3"].role == "tikv"
    error_message = "tikv-3 must have role tikv and index 3."
  }

  assert {
    condition = (
      aws_instance.node["tiflash-1"].instance_type == "r5.xlarge" &&
      one(aws_instance.node["tiflash-1"].ebs_block_device).iops == 4000 &&
      one(aws_instance.node["tiflash-1"].ebs_block_device).throughput == 250
    )
    error_message = "TiFlash instance type or data disk performance settings are wrong."
  }
}

run "explicit_ami_and_az" {
  command = plan

  variables {
    ami_id            = "ami-0fedcba9876543210"
    availability_zone = "ap-northeast-1b"
  }

  assert {
    condition     = alltrue([for n in aws_instance.node : n.ami == "ami-0fedcba9876543210"])
    error_message = "ami_id override must be used."
  }

  assert {
    condition     = length(data.aws_ssm_parameter.ubuntu_ami) == 0
    error_message = "SSM AMI lookup must be skipped when ami_id is set."
  }

  assert {
    condition     = aws_subnet.public.availability_zone == "ap-northeast-1b"
    error_message = "availability_zone override must be used."
  }
}

run "rejects_missing_pd" {
  command = plan

  variables {
    roles = {
      tikv = { count = 1, instance_type = "t3.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
      tidb = { count = 1, instance_type = "t3.large", root_volume_gb = 20, data_volume_gb = 20 }
    }
  }

  expect_failures = [var.roles]
}

run "rejects_unknown_role" {
  command = plan

  variables {
    roles = {
      pd    = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
      tikv  = { count = 1, instance_type = "t3.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
      tidb  = { count = 1, instance_type = "t3.large", root_volume_gb = 20, data_volume_gb = 20 }
      ticdc = { count = 1, instance_type = "t3.large", root_volume_gb = 20, data_volume_gb = 20 }
    }
  }

  expect_failures = [var.roles]
}

run "rejects_count_over_nine" {
  command = plan

  variables {
    roles = {
      pd   = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
      tikv = { count = 10, instance_type = "t3.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
      tidb = { count = 1, instance_type = "t3.large", root_volume_gb = 20, data_volume_gb = 20 }
    }
  }

  expect_failures = [var.roles]
}

run "rejects_bad_account_id" {
  command = plan

  variables {
    account_id = "12345"
  }

  expect_failures = [var.account_id]
}

run "rejects_subnet_outside_vpc" {
  command = plan

  variables {
    subnet_cidr = "10.99.1.0/24"
  }

  expect_failures = [aws_subnet.public]
}
