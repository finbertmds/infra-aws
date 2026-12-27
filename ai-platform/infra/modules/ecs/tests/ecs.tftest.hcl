mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { region = "ap-northeast-1" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  name        = "aip-test"
  environment = "dev"
  vpc_id      = "vpc-123"
  subnet_ids  = ["subnet-a", "subnet-b"]
  image       = "123456789012.dkr.ecr.ap-northeast-1.amazonaws.com/aip/app@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  workloads = {
    api      = { kind = "service", command = ["api"], load_balanced = true, auth_secret = true, bedrock = true, queues_send = ["reports"], autoscaling = "cpu", min_count = 2, desired_count = 2 }
    worker   = { kind = "service", command = ["worker", "--queue", "reports"], queues_consume = ["reports"], autoscaling = "backlog" }
    run-task = { kind = "task", command = ["run-task", "reconcile-stuck-jobs"], queues_send = ["reports"] }
    migrate  = { kind = "task", command = ["migrate"], db_access = "master" }
  }
  db = {
    host              = "db.internal"
    port              = 5432
    name              = "aiplatform"
    app_user          = "app_runtime"
    app_secret_arn    = "arn:aws:secretsmanager:ap-northeast-1:123456789012:secret:app"
    master_secret_arn = "arn:aws:secretsmanager:ap-northeast-1:123456789012:secret:master"
    security_group_id = "sg-db"
  }
  auth_secret_arn = "arn:aws:secretsmanager:ap-northeast-1:123456789012:secret:auth"
  queues = {
    reports = {
      url  = "https://sqs.ap-northeast-1.amazonaws.com/123456789012/aip-test-reports", arn = "arn:aws:sqs:ap-northeast-1:123456789012:aip-test-reports"
      name = "aip-test-reports", dlq_url = "u", dlq_arn = "arn:aws:sqs:ap-northeast-1:123456789012:aip-test-reports-dlq", dlq_name = "aip-test-reports-dlq", visibility_timeout = 120
    }
  }
  bedrock_resource_arns = ["arn:aws:bedrock:ap-northeast-1::foundation-model/anthropic.claude-haiku"]
  alb_target_group_arn  = "arn:aws:elasticloadbalancing:ap-northeast-1:123456789012:targetgroup/x/1"
  alb_security_group_id = "sg-alb"
  alb_resource_label    = "app/x/1/targetgroup/x/1"
}

run "services_and_tasks" {
  command = plan
  assert {
    condition     = toset(keys(aws_ecs_service.this)) == toset(["api", "worker"]) && length(aws_ecs_task_definition.this) == 4
    error_message = "services only for kind=service, task definitions for all workloads"
  }
  assert {
    condition     = alltrue([for s in aws_ecs_service.this : one(s.network_configuration).assign_public_ip == false])
    error_message = "ECS tasks must not get public IPs"
  }
  assert {
    condition     = alltrue([for s in aws_ecs_service.this : one(s.deployment_circuit_breaker).rollback])
    error_message = "deployment circuit breaker with rollback"
  }
  assert {
    condition     = aws_ecs_service.this["api"].desired_count == 2 && length(aws_ecs_service.this["api"].load_balancer) == 1
    error_message = "api behind the ALB with its desired count"
  }
}

run "one_image_command_per_workload_and_secrets" {
  command = plan
  assert {
    condition     = alltrue([for k, td in aws_ecs_task_definition.this : jsondecode(td.container_definitions)[0].image == var.image])
    error_message = "every workload runs the same digest-pinned image"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.this["worker"].container_definitions)[0].command == ["worker", "--queue", "reports"]
    error_message = "command selects the workload"
  }
  assert {
    condition     = toset([for s in jsondecode(aws_ecs_task_definition.this["api"].container_definitions)[0].secrets : s.name]) == toset(["DB_USER", "DB_PASSWORD", "AUTH_SECRET"])
    error_message = "api gets runtime DB creds + auth secret only"
  }
  assert {
    condition     = toset([for s in jsondecode(aws_ecs_task_definition.this["migrate"].container_definitions)[0].secrets : s.name]) == toset(["MIGRATION_DB_USER", "MIGRATION_DB_PASSWORD", "APP_DB_PASSWORD"])
    error_message = "migrate gets master creds"
  }
  assert {
    condition     = alltrue([for k, td in aws_ecs_task_definition.this : alltrue([for e in jsondecode(td.container_definitions)[0].environment : !strcontains(e.name, "PASSWORD") && e.name != "AUTH_SECRET"])])
    error_message = "no password in plain environment"
  }
  assert {
    condition     = contains([for e in jsondecode(aws_ecs_task_definition.this["worker"].container_definitions)[0].environment : e.name], "QUEUE_URL_REPORTS")
    error_message = "worker gets its queue URL"
  }
}

run "exec_is_off_by_default" {
  command = plan
  assert {
    condition     = alltrue([for s in aws_ecs_service.this : !s.enable_execute_command])
    error_message = "ECS Exec must be opt-in"
  }
}

run "exec_only_for_listed_services" {
  command = plan
  variables {
    exec_services = ["worker"]
  }
  assert {
    condition     = aws_ecs_service.this["worker"].enable_execute_command && !aws_ecs_service.this["api"].enable_execute_command
    error_message = "only the listed service gets ECS Exec"
  }
}

run "exec_rejects_unknown_service" {
  command = plan
  variables {
    exec_services = ["wroker"]
  }
  expect_failures = [var.exec_services]
}

run "backlog_scaling_handles_missing_data" {
  command = plan
  assert {
    condition     = strcontains(one([for q in aws_cloudwatch_metric_alarm.backlog_high["worker"].metric_query : q.expression if q.id == "backlog_per_task"]), "IF(FILL(running, 0) > 0")
    error_message = "backlog per task guards against a zero denominator"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.backlog_low["worker"].treat_missing_data == "breaching" && aws_cloudwatch_metric_alarm.backlog_high["worker"].treat_missing_data == "notBreaching"
    error_message = "missing data scales in, never out"
  }
  assert {
    condition     = aws_appautoscaling_target.this["worker"].min_capacity >= 1
    error_message = "no scale-from-zero trigger: keep at least one worker"
  }
}

run "image_must_be_digest" {
  command = plan
  variables {
    image = "123456789012.dkr.ecr.ap-northeast-1.amazonaws.com/aip/app:latest"
  }
  expect_failures = [var.image]
}
