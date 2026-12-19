data "aws_region" "current" {}

resource "aws_sns_topic" "alerts" {
  name              = "${var.name_prefix}-alerts"
  kms_master_key_id = var.kms_key_arn
}

resource "aws_sns_topic_subscription" "email" {
  for_each = toset(var.alarm_email_addresses)

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = each.value
}

locals {
  actions = [aws_sns_topic.alerts.arn]
  alb_dim = { LoadBalancer = var.alb_arn_suffix }
  tg_dim  = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.target_group_arn_suffix }
  ecs_dim = { ClusterName = var.ecs_cluster_name, ServiceName = var.ecs_service_name }
  rds_dim = { DBInstanceIdentifier = var.rds_identifier }

  alarms = {
    alb-5xx = {
      namespace = "AWS/ApplicationELB", metric = "HTTPCode_Target_5XX_Count", stat = "Sum"
      dims      = local.alb_dim, op = "GreaterThanThreshold", threshold = var.alarm_5xx_threshold, periods = 1
      desc      = "Metabase returned more than ${var.alarm_5xx_threshold} 5xx responses in 5 minutes"
    }
    alb-latency-p95 = {
      namespace = "AWS/ApplicationELB", metric = "TargetResponseTime", stat = "p95"
      dims      = local.alb_dim, op = "GreaterThanThreshold", threshold = 10, periods = 3
      desc      = "p95 response time above 10 s for 15 minutes"
    }
    healthy-hosts-low = {
      namespace = "AWS/ApplicationELB", metric = "HealthyHostCount", stat = "Minimum"
      dims      = local.tg_dim, op = "LessThanThreshold", threshold = var.min_healthy_hosts, periods = 2
      desc      = "Fewer than ${var.min_healthy_hosts} healthy Metabase tasks"
    }
    ecs-cpu-high = {
      namespace = "AWS/ECS", metric = "CPUUtilization", stat = "Average"
      dims      = local.ecs_dim, op = "GreaterThanThreshold", threshold = 85, periods = 3
      desc      = "Metabase service CPU above 85% for 15 minutes"
    }
    ecs-memory-high = {
      namespace = "AWS/ECS", metric = "MemoryUtilization", stat = "Average"
      dims      = local.ecs_dim, op = "GreaterThanThreshold", threshold = 85, periods = 3
      desc      = "Metabase service memory above 85% for 15 minutes"
    }
    rds-cpu-high = {
      namespace = "AWS/RDS", metric = "CPUUtilization", stat = "Average"
      dims      = local.rds_dim, op = "GreaterThanThreshold", threshold = 80, periods = 3
      desc      = "Application database CPU above 80% for 15 minutes"
    }
    rds-storage-low = {
      namespace = "AWS/RDS", metric = "FreeStorageSpace", stat = "Minimum"
      dims      = local.rds_dim, op = "LessThanThreshold", threshold = 5 * 1024 * 1024 * 1024, periods = 1
      desc      = "Application database free storage below 5 GiB"
    }
    rds-memory-low = {
      namespace = "AWS/RDS", metric = "FreeableMemory", stat = "Minimum"
      dims      = local.rds_dim, op = "LessThanThreshold", threshold = 128 * 1024 * 1024, periods = 3
      desc      = "Application database freeable memory below 128 MiB"
    }
    rds-connections-high = {
      namespace = "AWS/RDS", metric = "DatabaseConnections", stat = "Maximum"
      dims      = local.rds_dim, op = "GreaterThanThreshold", threshold = var.db_connections_threshold, periods = 2
      desc      = "Application database connections above ${var.db_connections_threshold}"
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = local.alarms

  alarm_name          = "${var.name_prefix}-${each.key}"
  alarm_description   = each.value.desc
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dims
  statistic           = contains(["Sum", "Average", "Minimum", "Maximum", "SampleCount"], each.value.stat) ? each.value.stat : null
  extended_statistic  = contains(["Sum", "Average", "Minimum", "Maximum", "SampleCount"], each.value.stat) ? null : each.value.stat
  period              = 300
  evaluation_periods  = each.value.periods
  comparison_operator = each.value.op
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = var.name_prefix

  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title = "ALB requests and 5xx", region = data.aws_region.current.region, stat = "Sum", period = 300
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", var.alb_arn_suffix],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title = "ECS CPU / memory", region = data.aws_region.current.region, stat = "Average", period = 300
          metrics = [
            ["AWS/ECS", "CPUUtilization", "ClusterName", var.ecs_cluster_name, "ServiceName", var.ecs_service_name],
            ["AWS/ECS", "MemoryUtilization", "ClusterName", var.ecs_cluster_name, "ServiceName", var.ecs_service_name],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title = "RDS CPU and connections", region = data.aws_region.current.region, stat = "Average", period = 300
          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", var.rds_identifier],
            ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", var.rds_identifier],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title = "Healthy targets / p95 latency", region = data.aws_region.current.region, period = 300
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.target_group_arn_suffix, { stat = "Minimum" }],
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p95" }],
          ]
        }
      },
    ]
  })
}
