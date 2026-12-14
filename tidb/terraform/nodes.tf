# One EC2 instance per entry in local.nodes ("<role>-<index>").
# Terraform only creates the machines; adding them to the TiDB cluster is a
# separate TiUP deploy/scale-out step. Power state is managed by scripts/lab.py
# and the session stop automation, never by Terraform.

resource "aws_instance" "node" {
  for_each = local.nodes

  ami                  = local.ami_id
  instance_type        = each.value.instance_type
  subnet_id            = aws_subnet.public.id
  iam_instance_profile = aws_iam_instance_profile.node.name
  vpc_security_group_ids = concat(
    [aws_security_group.cluster.id],
    each.value.role == "tiproxy" ? aws_security_group.tiproxy_target[*].id : [],
  )

  associate_public_ip_address          = true
  instance_initiated_shutdown_behavior = "stop"
  disable_api_termination              = false
  ebs_optimized                        = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = each.value.root_volume_gb
    encrypted             = true
    delete_on_termination = true

    tags = merge(local.common_tags, {
      Name    = "${local.name}-${each.key}-root"
      Role    = each.value.role
      NodeKey = each.key
    })
  }

  # Data volume mounted at /tidb-data by user data. It survives stop/start but
  # is deleted with the instance; snapshot it before destroy to keep data.
  ebs_block_device {
    device_name           = "/dev/sdf"
    volume_type           = "gp3"
    volume_size           = each.value.data_volume_gb
    iops                  = each.value.data_iops
    throughput            = each.value.data_throughput
    encrypted             = true
    delete_on_termination = true

    tags = merge(local.common_tags, {
      Name    = "${local.name}-${each.key}-data"
      Role    = each.value.role
      NodeKey = each.key
    })
  }

  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", {
    node_key    = each.key
    node_role   = each.value.role
    mount_point = local.data_mount_point
  })
  user_data_replace_on_change = false

  tags = {
    Name                    = "${local.name}-${each.key}"
    Role                    = each.value.role
    NodeKey                 = each.key
    (local.cluster_tag_key) = local.name
  }

  lifecycle {
    # - ami: a newer Ubuntu AMI in SSM must not replace existing nodes.
    # - user_data: changing it would make the provider stop/start the instance;
    #   it only matters on first boot anyway.
    # - ebs_block_device: every attribute of it forces replacement, which would
    #   delete the data volume. Resize existing data volumes with
    #   `aws ec2 modify-volume` + `resize2fs` instead (see README); new nodes
    #   still get the current roles settings.
    ignore_changes = [ami, user_data, ebs_block_device]
  }
}
