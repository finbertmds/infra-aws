locals {
  name = var.name

  # IAM conditions in other files match on this tag key, so keep it constant.
  cluster_tag_key = "DremioLabCluster"

  # Required tags come last so extra_tags cannot override them. Project/ManagedBy/
  # cluster tag follow the TiDB lab; SubSystem/Environment follow the design
  # document tagging rule (詳細設計書 2.2).
  common_tags = merge(var.extra_tags, {
    Project                 = "dremio-lab"
    SubSystem               = "dremio"
    Environment             = var.environment
    ManagedBy               = "terraform"
    (local.cluster_tag_key) = var.name
  })

  # One node today. The key keeps the TiDB lab "<role>-<index>" convention so the
  # CLI and the lab_config contract can grow to separate executors later.
  node_key  = "dremio-1"
  node_role = "coordinator-executor"

  create_network = var.existing_subnet_id == null

  vpc_id            = local.create_network ? aws_vpc.lab[0].id : data.aws_subnet.existing[0].vpc_id
  subnet_id         = local.create_network ? aws_subnet.public[0].id : data.aws_subnet.existing[0].id
  availability_zone = local.create_network ? coalesce(var.availability_zone, data.aws_availability_zones.available[0].names[0]) : data.aws_subnet.existing[0].availability_zone

  ami_id = var.ami_id != null ? var.ami_id : data.aws_ssm_parameter.al2023_ami[0].insecure_value

  # Data volume layout (see docs/architecture.md "Storage"):
  #   /dremio-data/dremio -> /opt/dremio/data in the container (paths.local: db, zk, spill, dist)
  #   /dremio-data/log    -> /var/log/dremio
  data_mount_point = "/dremio-data"

  # Dremio client ports (docs.dremio.com system requirements).
  dremio_ports = {
    web    = 9047
    jdbc   = 31010
    flight = 32010
  }

  instance_memory_mib = data.aws_ec2_instance_type.selected.memory_size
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
