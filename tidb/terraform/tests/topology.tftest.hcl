# Topology rendering tests. No AWS calls: the provider is mocked.
# Run from tidb/terraform: terraform init -backend=false && terraform test

mock_provider "cloudflare" {}
mock_provider "aws" {
  override_data {
    target = data.aws_availability_zones.available
    values = {
      names    = ["ap-northeast-1a", "ap-northeast-1b", "ap-northeast-1c"]
      zone_ids = ["apse2-az1", "apse2-az2", "apse2-az3"]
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

# Fixed private IPs; mock values are random otherwise.
override_resource {
  target = aws_instance.node["pd-1"]
  values = { private_ip = "10.42.1.11" }
}

override_resource {
  target = aws_instance.node["tikv-1"]
  values = { private_ip = "10.42.1.21" }
}

override_resource {
  target = aws_instance.node["tikv-2"]
  values = { private_ip = "10.42.1.22" }
}

override_resource {
  target = aws_instance.node["tikv-3"]
  values = { private_ip = "10.42.1.23" }
}

override_resource {
  target = aws_instance.node["tidb-1"]
  values = { private_ip = "10.42.1.31" }
}

override_resource {
  target = aws_instance.node["tiflash-1"]
  values = { private_ip = "10.42.1.41" }
}

override_resource {
  target = aws_instance.node["tiproxy-1"]
  values = { private_ip = "10.42.1.51" }
}

variables {
  account_id = "123456789012"
}

run "default_topology" {
  command = apply

  assert {
    condition     = local.tiup_cluster_name == "tidb-lab"
    error_message = "The TiUP cluster name must follow var.name."
  }

  assert {
    condition     = length(regexall("(?m)^  - host: ", local.topology_yaml)) == 3
    error_message = "The default topology must list exactly three servers."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "pd_servers:\n  - host: 10.42.1.11\n")
    error_message = "pd_servers must list pd-1 by private IP."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "tikv_servers:\n  - host: 10.42.1.21\n")
    error_message = "tikv_servers must list tikv-1 by private IP."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "tidb_servers:\n  - host: 10.42.1.31\n")
    error_message = "tidb_servers must list tidb-1 by private IP."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "replication.max-replicas: 1\n")
    error_message = "PD max-replicas must default to 1."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "deploy_dir: \"/tidb-data/deploy\"") && strcontains(local.topology_yaml, "data_dir: \"/tidb-data/data\"")
    error_message = "deploy_dir and data_dir must live on the /tidb-data volume."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "user: \"tidb\"") && strcontains(local.topology_yaml, "arch: \"amd64\"")
    error_message = "The global section must set user tidb and arch amd64."
  }

  assert {
    condition     = !strcontains(local.topology_yaml, "tiflash_servers") && !strcontains(local.topology_yaml, "tiproxy_servers")
    error_message = "TiFlash and TiProxy sections must be absent by default."
  }

  assert {
    condition     = !strcontains(local.topology_yaml, "monitoring_servers") && !strcontains(local.topology_yaml, "grafana_servers")
    error_message = "Monitoring is not deployed by default."
  }

  assert {
    condition     = can(yamldecode(local.topology_yaml))
    error_message = "The topology must be valid YAML."
  }

  assert {
    condition     = output.lab_config.topology_yaml == local.topology_yaml && output.lab_config.tidb_version == "v8.5.0"
    error_message = "lab_config must expose the topology and the pinned version."
  }
}

run "monitoring_on_control_node" {
  command = apply

  variables {
    enable_monitoring = true
  }

  assert {
    condition = (
      yamldecode(output.monitoring_scale_out_yaml).monitoring_servers[0].host == "10.42.1.31" &&
      yamldecode(output.monitoring_scale_out_yaml).monitoring_servers[0].ng_port == 12020 &&
      yamldecode(local.topology_yaml).grafana_servers[0].host == "10.42.1.31"
    )
    error_message = "Both deployment paths must use tidb-1 for monitoring and enable NgMonitoring."
  }

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.cluster_self["prometheus"].from_port == 9090 &&
      aws_vpc_security_group_ingress_rule.cluster_self["ng-monitoring"].from_port == 12020 &&
      !contains(keys(aws_vpc_security_group_ingress_rule.cluster_self), "grafana")
    )
    error_message = "Open the metrics ports within the cluster and leave Grafana accessible by SSM."
  }
}

run "optional_components_and_three_tikv" {
  command = apply

  variables {
    pd_max_replicas = 3
    roles = {
      pd      = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
      tikv    = { count = 3, instance_type = "t3.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
      tidb    = { count = 1, instance_type = "t3.large", root_volume_gb = 20, data_volume_gb = 20 }
      tiflash = { count = 1, instance_type = "r5.xlarge", root_volume_gb = 20, data_volume_gb = 100 }
      tiproxy = { count = 1, instance_type = "t3.medium", root_volume_gb = 20, data_volume_gb = 20 }
    }
  }

  assert {
    condition     = strcontains(local.topology_yaml, "tikv_servers:\n  - host: 10.42.1.21\n  - host: 10.42.1.22\n  - host: 10.42.1.23\n")
    error_message = "tikv_servers must list tikv-1..3 in index order."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "tiflash_servers:\n  - host: 10.42.1.41\n")
    error_message = "tiflash_servers must appear when TiFlash is enabled."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "tiproxy_servers:\n  - host: 10.42.1.51\n")
    error_message = "tiproxy_servers must appear when TiProxy is enabled."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "graceful-wait-before-shutdown: 15")
    error_message = "TiDB must wait for TiProxy session migration before shutdown."
  }

  assert {
    condition     = strcontains(local.topology_yaml, "replication.max-replicas: 3\n")
    error_message = "PD max-replicas must follow var.pd_max_replicas."
  }

  assert {
    condition     = length(yamldecode(local.topology_yaml).tikv_servers) == 3
    error_message = "The topology must decode with three TiKV servers."
  }
}

run "max_replicas_above_tikv_count_fails" {
  command = plan

  variables {
    pd_max_replicas = 3
  }

  expect_failures = [var.pd_max_replicas]
}

run "invalid_version_fails" {
  command = plan

  variables {
    tidb_version = "8.5"
  }

  expect_failures = [var.tidb_version]
}

override_resource {
  target = aws_instance.node["tidb-2"]
  values = { private_ip = "10.42.1.32" }
}

run "private_dns_default" {
  command = apply

  assert {
    condition     = aws_route53_zone.service[0].name == "tidb.data-platform.internal" && aws_route53_record.service[0].records == toset(["10.42.1.31"])
    error_message = "The private name must resolve to the TiDB SQL node, not to PD/TiKV."
  }
}

run "private_dns_disabled" {
  command = apply

  variables {
    private_dns_name = null
  }

  assert {
    condition     = length(aws_route53_zone.service) == 0 && output.private_dns_zone_id == null
    error_message = "Without private_dns_name no zone may exist."
  }
}

run "bad_private_dns_name" {
  command = plan

  variables {
    private_dns_name = "TIDB"
  }

  expect_failures = [var.private_dns_name]
}
