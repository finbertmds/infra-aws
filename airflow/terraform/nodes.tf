# The single Airflow node and its persistent data volume (pattern from the
# Dremio/Airbyte labs). Everything that must survive stop/start or an instance
# replacement lives on the separate data volume (metadata DB, DAGs, secrets,
# Docker data-root). Power state is managed by scripts/lab.py and the session
# stop automation, never by Terraform.

resource "aws_instance" "airflow" {
  ami                         = local.ami_id
  instance_type               = var.instance_type
  subnet_id                   = local.subnet_id
  availability_zone           = local.availability_zone
  iam_instance_profile        = aws_iam_instance_profile.node.name
  vpc_security_group_ids      = [aws_security_group.airflow.id]
  associate_public_ip_address = var.associate_public_ip

  instance_initiated_shutdown_behavior = "stop"
  disable_api_termination              = false
  ebs_optimized                        = true

  # IMDSv2 required. Hop limit 2: Airflow containers on the Compose bridge
  # network use the instance role (remote logging, S3/SSM hooks) one hop away.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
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

  user_data_base64            = base64gzip(local.bootstrap_user_data)
  user_data_replace_on_change = false

  tags = {
    Name                    = "${local.name}-${local.node_key}"
    Role                    = local.node_role
    NodeKey                 = local.node_key
    (local.cluster_tag_key) = local.name
  }

  lifecycle {
    ignore_changes = [ami, user_data_base64]

    precondition {
      condition     = local.instance_memory_mib >= 8192 && local.instance_vcpus >= 2
      error_message = "instance_type needs at least 2 vCPUs and 8 GiB memory (official Compose stack: >= 4 GB for Airflow plus Postgres/Redis/build)."
    }

    precondition {
      condition     = contains(data.aws_ec2_instance_type.selected.supported_architectures, "x86_64")
      error_message = "instance_type must support x86_64 (the AMI and the Compose binary are amd64)."
    }

    precondition {
      condition     = strcontains(var.airflow_image, ":${local.airflow_tag_expected}@")
      error_message = "airflow_image tag must be <airflow_version>-python<python_version> (${local.airflow_tag_expected}) so the image, the constraints file and the DAG code agree."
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
  instance_id = aws_instance.airflow.id

  stop_instance_before_detaching = true
}
