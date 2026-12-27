###############################################################################
# ECS on Fargate: one cluster, one image (pinned by digest), one task
# definition per workload, a service for each kind=service workload.
#
# Ownership: Terraform owns task definitions and services. The deployed image
# digest lives in SSM (see platform module) and is passed in as var.image, so
# a later `terraform apply` re-renders the same digest instead of reverting a
# deployment. CI deploys by updating that parameter and applying.
###############################################################################

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

locals {
  region     = data.aws_region.current.region
  account_id = data.aws_caller_identity.current.account_id
  services   = { for k, w in var.workloads : k => w if w.kind == "service" && var.create_services }

  queue_env = {
    for k, w in var.workloads : k => merge(
      { for q in distinct(concat(w.queues_consume, w.queues_send)) : "QUEUE_URL_${upper(q)}" => var.queues[q].url },
      length(w.queues_consume) == 1 ? { QUEUE_VISIBILITY_TIMEOUT = tostring(var.queues[w.queues_consume[0]].visibility_timeout) } : {}
    )
  }

  db_env = {
    DB_HOST        = var.db.host
    DB_PORT        = tostring(var.db.port)
    DB_NAME        = var.db.name
    DB_SSLMODE     = "verify-full"
    DB_SSLROOTCERT = "/etc/ssl/rds/global-bundle.pem"
    APP_DB_USER    = var.db.app_user
  }

  otel_env = var.enable_xray ? {
    OTEL_ENABLED                = "true"
    OTEL_EXPORTER_OTLP_ENDPOINT = "http://localhost:4318"
    OTEL_PROPAGATORS            = "xray,tracecontext"
  } : {}

  # ECS injects secrets at task start; values never appear in Terraform.
  secrets = {
    for k, w in var.workloads : k => merge(
      w.db_access == "runtime" ? {
        DB_USER     = "${var.db.app_secret_arn}:username::"
        DB_PASSWORD = "${var.db.app_secret_arn}:password::"
      } : {},
      w.db_access == "master" ? {
        MIGRATION_DB_USER     = "${var.db.master_secret_arn}:username::"
        MIGRATION_DB_PASSWORD = "${var.db.master_secret_arn}:password::"
        APP_DB_PASSWORD       = "${var.db.app_secret_arn}:password::"
      } : {},
      w.auth_secret ? { AUTH_SECRET = var.auth_secret_arn } : {},
      w.bedrock ? var.extra_secrets : {}
    )
  }

  secret_arns = {
    for k, w in var.workloads : k => distinct(concat(
      w.db_access == "runtime" ? [var.db.app_secret_arn] : [],
      w.db_access == "master" ? [var.db.master_secret_arn, var.db.app_secret_arn] : [],
      w.auth_secret ? [var.auth_secret_arn] : [],
      w.bedrock ? values(var.extra_secrets) : []
    ))
  }

  app_containers = {
    for k, w in var.workloads : k => merge({
      name        = "app"
      image       = var.image
      essential   = true
      command     = w.command
      stopTimeout = 60
      environment = [
        for ek, ev in merge(var.common_environment, w.db_access == "none" ? {} : local.db_env, local.queue_env[k], local.otel_env, w.environment, { SERVICE_NAME = k }) :
        { name = ek, value = ev }
      ]
      secrets = [for sk, sv in local.secrets[k] : { name = sk, valueFrom = sv }]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.workload[k].name
          awslogs-region        = local.region
          awslogs-stream-prefix = k
          mode                  = "non-blocking"
          max-buffer-size       = "4m"
        }
      }
      readonlyRootFilesystem = false
      }, [for _ in(w.load_balanced ? [1] : []) : {
        portMappings = [{ containerPort = var.container_port, protocol = "tcp", name = "http" }]
        healthCheck = {
          command     = ["CMD", "python", "-c", "import urllib.request,sys; urllib.request.urlopen('http://127.0.0.1:${var.container_port}${var.health_check_path}', timeout=3)"]
          interval    = 15
          timeout     = 5
          retries     = 3
          startPeriod = 20
        }
    }]...)
  }

  adot_container = {
    name      = "aws-otel-collector"
    image     = var.adot_image
    essential = false
    command   = ["--config=/etc/ecs/ecs-default-config.yaml"]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.adot.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "adot"
      }
    }
  }
}

resource "aws_ecs_cluster" "this" {
  name = var.name
  setting {
    name  = "containerInsights"
    value = var.container_insights
  }
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]
  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }
}

resource "aws_cloudwatch_log_group" "workload" {
  for_each          = var.workloads
  name              = "/ecs/${var.name}/${each.key}"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "adot" {
  name              = "/ecs/${var.name}/adot"
  retention_in_days = var.log_retention_days
}

# ---------------------------------------------------------------- IAM
data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:ecs:${local.region}:${local.account_id}:*"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

# Execution role (ECS agent): pull image, write logs, read injected secrets.
resource "aws_iam_role" "execution" {
  name               = "${var.name}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_secrets" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = distinct(flatten(values(local.secret_arns)))
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  name   = "read-injected-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_secrets.json
}

# Task roles (application code): one per workload, least privilege.
resource "aws_iam_role" "task" {
  for_each           = var.workloads
  name               = "${var.name}-${each.key}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "task" {
  for_each = var.workloads

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.workload[each.key].arn}:*"]
  }

  dynamic "statement" {
    for_each = length(each.value.queues_consume) > 0 ? [1] : []
    content {
      sid       = "ConsumeQueues"
      actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes"]
      resources = [for q in each.value.queues_consume : var.queues[q].arn]
    }
  }

  dynamic "statement" {
    for_each = length(each.value.queues_send) > 0 ? [1] : []
    content {
      sid       = "SendQueues"
      actions   = ["sqs:SendMessage", "sqs:GetQueueAttributes"]
      resources = [for q in each.value.queues_send : var.queues[q].arn]
    }
  }

  dynamic "statement" {
    for_each = each.value.bedrock && length(var.bedrock_resource_arns) > 0 ? [1] : []
    content {
      sid       = "BedrockConverse"
      actions   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
      resources = var.bedrock_resource_arns
    }
  }

  dynamic "statement" {
    for_each = contains(var.exec_services, each.key) ? [1] : []
    content {
      sid = "EcsExec"
      actions = [
        "ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel",
      ]
      resources = ["*"] # no resource-level permissions
    }
  }

  dynamic "statement" {
    for_each = var.enable_xray ? [1] : []
    content {
      sid       = "XRay"
      actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets", "xray:GetSamplingStatisticSummaries"]
      resources = ["*"]
    }
  }
}

resource "aws_iam_role_policy" "task" {
  for_each = var.workloads
  name     = "workload"
  role     = aws_iam_role.task[each.key].id
  policy   = data.aws_iam_policy_document.task[each.key].json
}

# ---------------------------------------------------------------- network
resource "aws_security_group" "workload" {
  for_each    = var.workloads
  name        = "${var.name}-${each.key}"
  description = "ECS workload ${each.key}"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.name}-${each.key}" }
}

resource "aws_vpc_security_group_egress_rule" "workload" {
  for_each          = var.workloads
  security_group_id = aws_security_group.workload[each.key].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "AWS APIs (endpoints/NAT), RDS and external providers via NAT"
}

resource "aws_vpc_security_group_ingress_rule" "from_alb" {
  for_each                     = { for k, w in var.workloads : k => w if w.load_balanced }
  security_group_id            = aws_security_group.workload[each.key].id
  referenced_security_group_id = var.alb_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.container_port
  to_port                      = var.container_port
  description                  = "From internal ALB"
}

# ---------------------------------------------------------------- tasks
resource "aws_ecs_task_definition" "this" {
  for_each                 = var.workloads
  family                   = "${var.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = each.value.cpu
  memory                   = each.value.memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task[each.key].arn
  container_definitions    = jsonencode(concat([local.app_containers[each.key]], var.enable_xray ? [local.adot_container] : []))

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }
}

resource "aws_ecs_service" "this" {
  for_each                           = local.services
  name                               = each.key
  cluster                            = aws_ecs_cluster.this.id
  task_definition                    = aws_ecs_task_definition.this[each.key].arn
  desired_count                      = each.value.desired_count
  launch_type                        = "FARGATE"
  platform_version                   = "LATEST"
  propagate_tags                     = "SERVICE"
  enable_ecs_managed_tags            = true
  enable_execute_command             = contains(var.exec_services, each.key)
  health_check_grace_period_seconds  = each.value.load_balanced ? 30 : null
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  wait_for_steady_state              = false

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = [aws_security_group.workload[each.key].id]
    assign_public_ip = false
  }

  dynamic "load_balancer" {
    for_each = each.value.load_balanced ? [1] : []
    content {
      target_group_arn = var.alb_target_group_arn
      container_name   = "app"
      container_port   = var.container_port
    }
  }

  lifecycle {
    ignore_changes = [desired_count] # owned by Application Auto Scaling
  }
}

# ---------------------------------------------------------------- autoscaling
resource "aws_appautoscaling_target" "this" {
  for_each           = { for k, w in local.services : k => w if w.autoscaling != "none" }
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.this.name}/${aws_ecs_service.this[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = each.value.min_count
  max_capacity       = each.value.max_count
}

resource "aws_appautoscaling_policy" "cpu" {
  for_each           = { for k, w in local.services : k => w if w.autoscaling == "cpu" }
  name               = "${each.key}-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = "ecs"
  resource_id        = aws_appautoscaling_target.this[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.this[each.key].scalable_dimension
  target_tracking_scaling_policy_configuration {
    target_value       = var.api_cpu_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

resource "aws_appautoscaling_policy" "requests" {
  for_each           = { for k, w in local.services : k => w if w.autoscaling == "cpu" && w.load_balanced }
  name               = "${each.key}-requests"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = "ecs"
  resource_id        = aws_appautoscaling_target.this[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.this[each.key].scalable_dimension
  target_tracking_scaling_policy_configuration {
    target_value       = var.api_requests_per_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = var.alb_resource_label
    }
  }
}

# Backlog per task = visible messages / running tasks. FILL() turns missing
# datapoints into 0, IF() avoids dividing by zero when no task is running
# (then the backlog itself is compared). Step scaling + alarms is used because
# alarms support the full metric-math function set.
locals {
  backlog = { for k, w in local.services : k => w if w.autoscaling == "backlog" }
}

resource "aws_appautoscaling_policy" "backlog_out" {
  for_each           = local.backlog
  name               = "${each.key}-backlog-out"
  policy_type        = "StepScaling"
  service_namespace  = "ecs"
  resource_id        = aws_appautoscaling_target.this[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.this[each.key].scalable_dimension
  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 60
    metric_aggregation_type = "Maximum"
    step_adjustment {
      metric_interval_lower_bound = 0
      metric_interval_upper_bound = each.value.backlog_target * 2
      scaling_adjustment          = 1
    }
    step_adjustment {
      metric_interval_lower_bound = each.value.backlog_target * 2
      scaling_adjustment          = 2
    }
  }
}

resource "aws_appautoscaling_policy" "backlog_in" {
  for_each           = local.backlog
  name               = "${each.key}-backlog-in"
  policy_type        = "StepScaling"
  service_namespace  = "ecs"
  resource_id        = aws_appautoscaling_target.this[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.this[each.key].scalable_dimension
  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 300
    metric_aggregation_type = "Maximum"
    step_adjustment {
      metric_interval_upper_bound = 0
      scaling_adjustment          = -1
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "backlog_high" {
  for_each            = local.backlog
  alarm_name          = "${var.name}-${each.key}-backlog-high"
  alarm_description   = "Backlog per task above ${each.value.backlog_target}: scale out"
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.backlog_target
  evaluation_periods  = 2
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_appautoscaling_policy.backlog_out[each.key].arn]

  metric_query {
    id          = "backlog_per_task"
    expression  = "FILL(visible, 0) / IF(FILL(running, 0) > 0, FILL(running, 0), 1)"
    label       = "Backlog per task"
    return_data = true
  }
  metric_query {
    id = "visible"
    metric {
      namespace   = "AWS/SQS"
      metric_name = "ApproximateNumberOfMessagesVisible"
      period      = 60
      stat        = "Maximum"
      dimensions  = { QueueName = var.queues[each.value.queues_consume[0]].name }
    }
  }
  metric_query {
    id = "running"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "RunningTaskCount"
      period      = 60
      stat        = "Average"
      dimensions  = { ClusterName = aws_ecs_cluster.this.name, ServiceName = each.key }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "backlog_low" {
  for_each            = local.backlog
  alarm_name          = "${var.name}-${each.key}-backlog-low"
  alarm_description   = "Backlog per task low for 10 minutes: scale in (never below min_count)"
  comparison_operator = "LessThanThreshold"
  threshold           = max(1, floor(each.value.backlog_target * 0.3))
  evaluation_periods  = 10
  treat_missing_data  = "breaching" # no data at all = idle queue
  alarm_actions       = [aws_appautoscaling_policy.backlog_in[each.key].arn]

  metric_query {
    id          = "backlog_per_task"
    expression  = "FILL(visible, 0) / IF(FILL(running, 0) > 0, FILL(running, 0), 1)"
    label       = "Backlog per task"
    return_data = true
  }
  metric_query {
    id = "visible"
    metric {
      namespace   = "AWS/SQS"
      metric_name = "ApproximateNumberOfMessagesVisible"
      period      = 60
      stat        = "Maximum"
      dimensions  = { QueueName = var.queues[each.value.queues_consume[0]].name }
    }
  }
  metric_query {
    id = "running"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "RunningTaskCount"
      period      = 60
      stat        = "Average"
      dimensions  = { ClusterName = aws_ecs_cluster.this.name, ServiceName = each.key }
    }
  }
}
