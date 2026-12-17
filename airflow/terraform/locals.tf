locals {
  name = var.name

  # IAM conditions in other files match on this tag key, so keep it constant.
  cluster_tag_key = "AirflowLabCluster"

  common_tags = merge(var.extra_tags, {
    Project                 = "airflow-lab"
    SubSystem               = "airflow"
    Environment             = var.environment
    ManagedBy               = "terraform"
    (local.cluster_tag_key) = var.name
  })

  node_key  = "airflow-1"
  node_role = "airflow-compose"

  create_network = var.existing_subnet_id == null

  vpc_id            = local.create_network ? aws_vpc.lab[0].id : data.aws_subnet.existing[0].vpc_id
  subnet_id         = local.create_network ? aws_subnet.public[0].id : data.aws_subnet.existing[0].id
  availability_zone = local.create_network ? coalesce(var.availability_zone, data.aws_availability_zones.available[0].names[0]) : data.aws_subnet.existing[0].availability_zone

  ami_id = var.ami_id != null ? var.ami_id : data.aws_ssm_parameter.al2023_ami[0].insecure_value

  # Data volume layout (docs/architecture.md "Storage"):
  #   /airflow-data/docker    Docker data-root (images incl. the locally built Airflow image)
  #   /airflow-data/postgres  Postgres metadata DB (DAG runs, connections, variables, users)
  #   /airflow-data/dags      DAGs synced from s3://<dags bucket>/dags/
  #   /airflow-data/logs      local task/component logs (also shipped to S3)
  #   /airflow-data/secrets   0700: Fernet key, JWT secret, DB/admin passwords (copy in SSM)
  #   /airflow-data/compose   docker-compose.yaml, .env, Dockerfile
  data_mount_point = "/airflow-data"

  # SSM SecureString path of the generated Airflow secrets (never in Terraform state).
  secrets_parameter_prefix = "/airflow-lab/${local.name}/secrets"

  airflow_tag_expected = "${var.airflow_version}-python${var.python_version}"
  constraints_url      = "https://raw.githubusercontent.com/apache/airflow/constraints-${var.airflow_version}/constraints-${var.python_version}.txt"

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
