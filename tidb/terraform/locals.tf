locals {
  name = var.name

  # IAM conditions in other files match on this tag key, so keep it constant.
  cluster_tag_key = "TidbLabCluster"

  # Required tags come last so extra_tags cannot override them.
  common_tags = merge(var.extra_tags, {
    Project                 = "tidb-lab"
    ManagedBy               = "terraform"
    (local.cluster_tag_key) = var.name
  })

  # Stable node keys "<role>-<index>" (index from 1). Raising a role count only
  # adds keys; existing keys never change, so existing instances are untouched.
  nodes = merge([
    for role, cfg in var.roles : {
      for i in range(cfg.count) : "${role}-${i + 1}" => {
        role            = role
        index           = i + 1
        instance_type   = cfg.instance_type
        root_volume_gb  = cfg.root_volume_gb
        data_volume_gb  = cfg.data_volume_gb
        data_iops       = cfg.data_iops
        data_throughput = cfg.data_throughput
      }
    }
  ]...)

  # TiUP runs on this node; it also receives SQL port forwarding.
  control_node_key = "tidb-1"

  availability_zone = coalesce(var.availability_zone, data.aws_availability_zones.available.names[0])
  ami_id            = var.ami_id != null ? var.ami_id : data.aws_ssm_parameter.ubuntu_ami[0].insecure_value

  # Mount point of the encrypted data volume; TiUP deploy_dir/data_dir live below it.
  data_mount_point = "/tidb-data"
}

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_ssm_parameter" "ubuntu_ami" {
  count = var.ami_id == null ? 1 : 0

  name = "/aws/service/canonical/ubuntu/server/22.04/stable/current/amd64/hvm/ebs-gp2/ami-id"
}
