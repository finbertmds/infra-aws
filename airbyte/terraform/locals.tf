locals {
  name = var.name

  # IAM conditions in other files match on this tag key, so keep it constant.
  cluster_tag_key = "AirbyteLabCluster"

  # Required tags come last so extra_tags cannot override them. Project/ManagedBy/
  # cluster tag follow the TiDB lab; SubSystem/Environment follow the design
  # document tagging rule (詳細設計書 2.2).
  common_tags = merge(var.extra_tags, {
    Project                 = "airbyte-lab"
    SubSystem               = "airbyte"
    Environment             = var.environment
    ManagedBy               = "terraform"
    (local.cluster_tag_key) = var.name
  })

  node_key  = "airbyte-1"
  node_role = "airbyte-abctl"

  create_network = var.existing_subnet_id == null

  vpc_id            = local.create_network ? aws_vpc.lab[0].id : data.aws_subnet.existing[0].vpc_id
  subnet_id         = local.create_network ? aws_subnet.public[0].id : data.aws_subnet.existing[0].id
  availability_zone = local.create_network ? coalesce(var.availability_zone, data.aws_availability_zones.available[0].names[0]) : data.aws_subnet.existing[0].availability_zone

  ami_id = var.ami_id != null ? var.ami_id : data.aws_ssm_parameter.al2023_ami[0].insecure_value

  # Data volume layout (docs/architecture.md "Storage"):
  #   /airbyte-data/docker      Docker data-root: kind node container, images, containerd, etcd
  #   /airbyte-data/abctl-home  HOME of abctl: .airbyte/abctl/data = local-path PVs (Postgres, MinIO)
  #   /airbyte-data/config      values.yaml rendered by the bootstrap
  data_mount_point = "/airbyte-data"

  # SSM Parameter Store (SecureString) path where the node stores the Airbyte
  # credentials printed by `abctl local credentials`. Never in Terraform state.
  credentials_parameter_prefix = "/airbyte-lab/${local.name}/credentials"

  instance_memory_mib = data.aws_ec2_instance_type.selected.memory_size
  instance_vcpus      = data.aws_ec2_instance_type.selected.default_vcpus
}

data "aws_availability_zones" "available" {
  count = local.create_network ? 1 : 0

  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_subnet" "existing" {
  count = local.create_network ? 0 : 1

  id = var.existing_subnet_id
}

data "aws_ssm_parameter" "al2023_ami" {
  count = var.ami_id == null ? 1 : 0

  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_ec2_instance_type" "selected" {
  instance_type = var.instance_type
}
