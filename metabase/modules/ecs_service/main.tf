data "aws_region" "current" {}
data "aws_partition" "current" {}

locals {
  cluster_name   = "${var.name_prefix}-ecs-cluster"
  service_name   = "${var.name_prefix}-ecs-service"
  container_name = "metabase"
  log_group_name = "/ecs/${var.name_prefix}"
  is_prod        = var.environment == "prod"

  base_environment = {
    MB_DB_TYPE                                 = "postgres"
    MB_DB_HOST                                 = var.db_host
    MB_DB_PORT                                 = tostring(var.db_port)
    MB_DB_DBNAME                               = var.db_name
    MB_SITE_URL                                = var.site_url
    MB_JETTY_PORT                              = tostring(var.container_port)
    MB_APPLICATION_DB_MAX_CONNECTION_POOL_SIZE = tostring(var.app_db_pool_size)
    MB_CHECK_FOR_UPDATES                       = "false"
    MB_ANON_TRACKING_ENABLED                   = "false"
    JAVA_TIMEZONE                              = var.timezone
    JAVA_OPTS                                  = "-XX:MaxRAMPercentage=${var.java_max_ram_percentage}"
  }

  environment = merge(var.extra_environment, local.base_environment)

  # Fargate CPU -> allowed memory (MiB).
  fargate_memory = {
    256   = [512, 1024, 2048]
    512   = [1024, 2048, 3072, 4096]
    1024  = [for g in range(2, 9) : g * 1024]
    2048  = [for g in range(4, 17) : g * 1024]
    4096  = [for g in range(8, 31) : g * 1024]
    8192  = [for g in range(16, 61, 4) : g * 1024]
    16384 = [for g in range(32, 121, 8) : g * 1024]
  }
}

resource "aws_cloudwatch_log_group" "this" {
  name              = local.log_group_name
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn
}

resource "aws_ecs_cluster" "this" {
  #checkov:skip=CKV_AWS_65:Controlled by enable_container_insights: on in prod, off in dev to save cost.
  name = local.cluster_name

  setting {
    name  = "containerInsights"
    value = var.enable_container_insights ? "enabled" : "disabled"
  }

  tags = { Name = local.cluster_name }
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }
}

data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "${var.name_prefix}-ecs-execution-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_secrets" {
  statement {
    sid       = "ReadMetabaseSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.db_secret_arn, var.encryption_key_secret_arn]
  }

  statement {
    sid       = "DecryptSecretsAndImages"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  name   = "read-metabase-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_secrets.json
}

resource "aws_iam_role" "task" {
  name               = "${var.name_prefix}-ecs-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "task_exec" {
  statement {
    sid = "EcsExecSessionManager"
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "task_exec" {
  count = var.enable_ecs_exec ? 1 : 0

  name   = "ecs-exec"
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.task_exec.json
}

resource "aws_ecs_task_definition" "this" {
  family                   = "${var.name_prefix}-metabase"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.cpu)
  memory                   = tostring(var.memory)
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }

  container_definitions = jsonencode([{
    name      = local.container_name
    image     = var.image
    essential = true
    # run_metabase.sh starts Java directly when not root; /plugins is world-writable in the image.
    user        = "2000:2000"
    stopTimeout = 60

    portMappings = [{
      containerPort = var.container_port
      protocol      = "tcp"
    }]

    environment = [for k in sort(keys(local.environment)) : { name = k, value = local.environment[k] }]

    secrets = [
      { name = "MB_DB_USER", valueFrom = "${var.db_secret_arn}:username::" },
      { name = "MB_DB_PASS", valueFrom = "${var.db_secret_arn}:password::" },
      { name = "MB_ENCRYPTION_SECRET_KEY", valueFrom = var.encryption_key_secret_arn },
    ]

    linuxParameters = {
      initProcessEnabled = true
    }

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.this.name
        awslogs-region        = data.aws_region.current.region
        awslogs-stream-prefix = "metabase"
      }
    }
  }])

  lifecycle {
    precondition {
      condition     = contains(lookup(local.fargate_memory, var.cpu, []), var.memory)
      error_message = "ecs_memory ${var.memory} is not a valid Fargate size for ecs_cpu ${var.cpu}."
    }
    precondition {
      condition     = !local.is_prod || can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$", var.image))
      error_message = "prod: metabase_image must be an ECR image pinned by digest (repo@sha256:...)."
    }
  }
}

resource "aws_ecs_service" "this" {
  name                              = local.service_name
  cluster                           = aws_ecs_cluster.this.id
  task_definition                   = aws_ecs_task_definition.this.arn
  desired_count                     = var.desired_count
  launch_type                       = "FARGATE"
  platform_version                  = "LATEST"
  health_check_grace_period_seconds = var.health_check_grace_period
  enable_execute_command            = var.enable_ecs_exec
  enable_ecs_managed_tags           = true
  propagate_tags                    = "SERVICE"
  wait_for_steady_state             = var.wait_for_steady_state

  deployment_minimum_healthy_percent = var.deployment_minimum_healthy_percent
  deployment_maximum_percent         = var.deployment_maximum_percent

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = var.app_subnet_ids
    security_groups  = [var.app_security_group_id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = var.target_group_arn
    container_name   = local.container_name
    container_port   = var.container_port
  }

  tags = { Name = local.service_name }

  # Autoscaling and the DEV off-hours schedule own the running count after creation.
  lifecycle {
    ignore_changes = [desired_count]

    precondition {
      condition     = !local.is_prod || !var.enable_ecs_exec
      error_message = "prod: ECS Exec must be disabled."
    }
    precondition {
      condition     = !local.is_prod || var.desired_count >= 2
      error_message = "prod: at least two Metabase tasks are required."
    }
  }

  depends_on = [aws_iam_role_policy.execution_secrets]
}

resource "aws_appautoscaling_target" "this" {
  count = var.enable_autoscaling ? 1 : 0

  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.this.name}/${aws_ecs_service.this.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.min_capacity
  max_capacity       = var.max_capacity
}

resource "aws_appautoscaling_policy" "cpu" {
  count = var.enable_autoscaling ? 1 : 0

  name               = "${var.name_prefix}-cpu-target"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.this[0].service_namespace
  resource_id        = aws_appautoscaling_target.this[0].resource_id
  scalable_dimension = aws_appautoscaling_target.this[0].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = var.autoscaling_cpu_target
    scale_in_cooldown  = 600
    scale_out_cooldown = 120

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

resource "aws_appautoscaling_policy" "memory" {
  count = var.enable_autoscaling ? 1 : 0

  name               = "${var.name_prefix}-memory-target"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.this[0].service_namespace
  resource_id        = aws_appautoscaling_target.this[0].resource_id
  scalable_dimension = aws_appautoscaling_target.this[0].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = var.autoscaling_memory_target
    scale_in_cooldown  = 600
    scale_out_cooldown = 120

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageMemoryUtilization"
    }
  }
}
