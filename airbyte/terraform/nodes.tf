# The single Airbyte node and its persistent data volume (pattern from the Dremio lab).
#
# abctl runs Airbyte in a kind (Kubernetes-in-Docker) cluster. Everything that
# must survive stop/start or an instance replacement lives on the separate data
# volume: Docker data-root (kind node, images) and the abctl home (local-path
# persistent volumes of the Airbyte Postgres metadata DB). Power state is
# managed by scripts/lab.py and the session stop automation, never by Terraform.

resource "aws_instance" "airbyte" {
  ami                         = local.ami_id
  instance_type               = var.instance_type
  subnet_id                   = local.subnet_id
  availability_zone           = local.availability_zone
  iam_instance_profile        = aws_iam_instance_profile.node.name
  vpc_security_group_ids      = [aws_security_group.airbyte.id]
  associate_public_ip_address = var.associate_public_ip

  instance_initiated_shutdown_behavior = "stop"
  disable_api_termination              = false
  ebs_optimized                        = true

  # IMDSv2 required. Hop limit 3: Airbyte pods (S3 storage with instanceProfile
  # auth, S3 destination connector) reach IMDS through the pod network and the
  # kind node container, i.e. two extra hops beyond the host.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 3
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

  # gzip: cloud-init decompresses it; keeps the bootstrap below the 16 KiB limit.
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
    # - user_data_base64: first boot only; later changes go through `lab.py configure`.
    ignore_changes = [ami, user_data_base64]

    precondition {
      condition     = local.instance_memory_mib >= 8192
      error_message = "instance_type needs at least 8 GiB memory (Airbyte abctl requirement)."
    }

    precondition {
      condition     = local.instance_vcpus >= (var.low_resource_mode ? 2 : 4)
      error_message = "instance_type needs at least 4 vCPUs (2 with low_resource_mode = true)."
    }

    precondition {
      condition     = contains(data.aws_ec2_instance_type.selected.supported_architectures, "x86_64")
      error_message = "instance_type must support x86_64 (the AMI and the abctl binary are amd64)."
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
  instance_id = aws_instance.airbyte.id

  stop_instance_before_detaching = true
}
