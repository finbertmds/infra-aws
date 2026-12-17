# The single Dremio node (coordinator + executor) and its persistent data volume.
#
# The data volume is a separate aws_ebs_volume (not an ebs_block_device inside
# the instance) so it survives an instance replacement: a new instance attaches
# the same volume and the bootstrap mounts it without formatting. Power state is
# managed by scripts/lab.py and the session stop automation, never by Terraform.

resource "aws_instance" "dremio" {
  ami                         = local.ami_id
  instance_type               = var.instance_type
  subnet_id                   = local.subnet_id
  availability_zone           = local.availability_zone
  iam_instance_profile        = aws_iam_instance_profile.node.name
  vpc_security_group_ids      = [aws_security_group.dremio.id]
  associate_public_ip_address = var.associate_public_ip

  instance_initiated_shutdown_behavior = "stop"
  disable_api_termination              = false
  ebs_optimized                        = true

  # Hop limit 1 is enough: the container uses host networking, so Dremio's S3
  # "EC2 Metadata" credentials come from IMDS in one hop.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true

    tags = merge(local.common_tags, {
      Name    = "${local.name}-${local.node_key}-root"
      NodeKey = local.node_key
    })
  }

  # Compressed: cloud-init decompresses gzip user data. Keeps the script well
  # below the 16 KiB user data limit.
  user_data_base64            = base64gzip(local.bootstrap_user_data)
  user_data_replace_on_change = false

  tags = {
    Name                    = "${local.name}-${local.node_key}"
    Role                    = local.node_role
    NodeKey                 = local.node_key
    (local.cluster_tag_key) = local.name
  }

  lifecycle {
    # - ami: a newer AL2023 AMI in SSM must not replace the node.
    # - user_data_base64: first boot only; later changes are applied with
    #   `lab.py configure` (SSM document dremio.tf) instead of a stop/start.
    ignore_changes = [ami, user_data_base64]

    precondition {
      condition     = local.instance_memory_mib >= 16384
      error_message = "instance_type needs at least 16 GiB memory for Dremio (coordinator + executor). The PoC failed on 8 GB."
    }

    precondition {
      condition     = contains(data.aws_ec2_instance_type.selected.supported_architectures, "x86_64")
      error_message = "instance_type must support x86_64 (the AMI and the pinned image are amd64)."
    }
  }
}

resource "aws_ebs_volume" "data" {
  availability_zone = local.availability_zone
  type              = "gp3"
  size              = var.data_volume_gb
  iops              = var.data_volume_iops
  throughput        = var.data_volume_throughput
  encrypted         = true
  final_snapshot    = var.data_volume_final_snapshot

  tags = {
    Name                    = "${local.name}-${local.node_key}-data"
    NodeKey                 = local.node_key
    (local.cluster_tag_key) = local.name
  }
}

resource "aws_volume_attachment" "data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.dremio.id

  # Detach cleanly on destroy/replacement: stop the instance first so the
  # filesystem is unmounted by a normal shutdown.
  stop_instance_before_detaching = true
}
