# Cluster lifecycle: 4-hour sessions with an AWS-side auto-stop.
#
# scripts/lab.py start creates a one-time EventBridge Scheduler schedule in
# aws_scheduler_schedule_group.sessions BEFORE it starts any EC2 instance. At the
# session deadline the schedule starts the SSM Automation document below, which
# stops TiDB services with a bounded timeout and then stops every instance.
# scripts/lab.py stop runs the same document manually. Session state and the
# operator lock live in SSM Parameter Store; the scripts create and delete those
# parameters, Terraform only scopes IAM to their ARNs.
# Contract: docs/contract.md ("Do cluster lifecycle cung cấp").

variable "session_duration_minutes" {
  description = "Length of a lab session, counted from `start` (startup time included). The cluster is stopped automatically at the end."
  type        = number
  default     = 240

  validation {
    condition     = var.session_duration_minutes >= 15 && var.session_duration_minutes <= 720 && floor(var.session_duration_minutes) == var.session_duration_minutes
    error_message = "session_duration_minutes must be a whole number between 15 and 720."
  }
}

variable "service_stop_timeout_seconds" {
  description = "Total time the stop procedure gives TiDB services to stop before it stops the EC2 instances anyway."
  type        = number
  default     = 600

  validation {
    condition     = var.service_stop_timeout_seconds >= 60 && var.service_stop_timeout_seconds <= 3600 && floor(var.service_stop_timeout_seconds) == var.service_stop_timeout_seconds
    error_message = "service_stop_timeout_seconds must be a whole number between 60 and 3600."
  }
}

locals {
  lifecycle_parameter_prefix = "/tidb-lab/${local.name}"
  session_parameter_name     = "${local.lifecycle_parameter_prefix}/session"
  lock_parameter_name        = "${local.lifecycle_parameter_prefix}/lock"
  stop_document_name         = "${local.name}-stop-cluster"
  schedule_group_name        = "${local.name}-sessions"
  schedule_name_prefix       = "${local.name}-stop-"

  # Leave time for both monitoring roles in the sequential stop procedure.
  service_step_timeout_seconds = var.enable_monitoring ? floor(var.service_stop_timeout_seconds / 7) : max(30, floor(var.service_stop_timeout_seconds / 5))

  ssm_arn_prefix        = "arn:aws:ssm:${var.region}:${var.account_id}"
  session_parameter_arn = "${local.ssm_arn_prefix}:parameter${local.session_parameter_name}"
  lock_parameter_arn    = "${local.ssm_arn_prefix}:parameter${local.lock_parameter_name}"
  # SecureString written by scripts/tidblab/credentials.py; never read by Terraform.
  root_password_parameter_arn = "${local.ssm_arn_prefix}:parameter${local.lifecycle_parameter_prefix}/root-password"
  run_shell_document_arn      = "arn:aws:ssm:${var.region}::document/AWS-RunShellScript"
  port_forward_doc_arn        = "arn:aws:ssm:${var.region}::document/AWS-StartPortForwardingSession"
  stop_definition_arns        = ["${local.ssm_arn_prefix}:automation-definition/${local.stop_document_name}:$DEFAULT", "${local.ssm_arn_prefix}:automation-definition/${local.stop_document_name}:*"]
  schedule_arn_pattern        = "arn:aws:scheduler:${var.region}:${var.account_id}:schedule/${local.schedule_group_name}/${local.schedule_name_prefix}*"
  cluster_instance_arns       = [for key in keys(local.nodes) : aws_instance.node[key].arn]
  control_instance_arn        = aws_instance.node[local.control_node_key].arn
  cluster_tag_condition       = { "aws:ResourceTag/${local.cluster_tag_key}" = local.name }
  scheduler_target_arn        = "arn:aws:scheduler:::aws-sdk:ssm:startAutomationExecution"
  stop_document_rendered      = templatefile("${path.module}/templates/stop-automation.yaml.tftpl", local.stop_document_vars)
  stop_document_instances     = [for key in sort(keys(local.nodes)) : aws_instance.node[key].id]

  stop_document_vars = {
    automation_role_arn          = aws_iam_role.stop_automation.arn
    session_parameter_name       = local.session_parameter_name
    control_instance_id          = aws_instance.node[local.control_node_key].id
    instance_ids                 = local.stop_document_instances
    services_script              = "/usr/local/bin/tidb-lab-services"
    service_stop_timeout_seconds = var.service_stop_timeout_seconds
    service_step_timeout_seconds = local.service_step_timeout_seconds
  }

  lifecycle_config = {
    session_duration_minutes     = var.session_duration_minutes
    service_stop_timeout_seconds = var.service_stop_timeout_seconds
    stop_document_name           = aws_ssm_document.stop_cluster.name
    schedule_group_name          = aws_scheduler_schedule_group.sessions.name
    schedule_name_prefix         = local.schedule_name_prefix
    scheduler_target_arn         = local.scheduler_target_arn
    scheduler_role_arn           = aws_iam_role.scheduler.arn
    automation_role_arn          = aws_iam_role.stop_automation.arn
    session_parameter_name       = local.session_parameter_name
    lock_parameter_name          = local.lock_parameter_name
    lock_ttl_seconds             = 3600
  }
}

# --- SSM Automation: the single stop procedure (auto-stop and manual stop) ---------

resource "aws_ssm_document" "stop_cluster" {
  name            = local.stop_document_name
  document_type   = "Automation"
  document_format = "YAML"
  content         = local.stop_document_rendered

  tags = {
    Name = local.stop_document_name
  }

  # The role must exist (with its policy) before the document can be executed.
  depends_on = [aws_iam_role_policy.stop_automation]
}

resource "aws_iam_role" "stop_automation" {
  name        = "${local.name}-stop-automation"
  description = "Assumed by SSM Automation ${local.stop_document_name} to stop the ${local.name} cluster."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "SsmAutomation"
      Effect    = "Allow"
      Principal = { Service = "ssm.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ssm:*:${var.account_id}:automation-execution/*" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "stop_automation" {
  name = "stop-cluster"
  role = aws_iam_role.stop_automation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "StopClusterInstances"
        Effect    = "Allow"
        Action    = "ec2:StopInstances"
        Resource  = "arn:aws:ec2:${var.region}:${var.account_id}:instance/*"
        Condition = { StringEquals = local.cluster_tag_condition }
      },
      {
        Sid      = "DescribeInstances"
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances", "ec2:DescribeInstanceStatus"]
        Resource = "*"
      },
      {
        Sid      = "StopServicesOnControlNode"
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = [local.control_instance_arn, local.run_shell_document_arn]
      },
      {
        Sid    = "ReadCommandResults"
        Effect = "Allow"
        Action = [
          "ssm:GetCommandInvocation",
          "ssm:ListCommandInvocations",
          "ssm:ListCommands",
          "ssm:DescribeInstanceInformation",
        ]
        Resource = "*"
      },
      {
        Sid      = "ReadSession"
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = local.session_parameter_arn
      },
    ]
  })
}

# --- EventBridge Scheduler: one-time schedules created per session by lab.py --------

resource "aws_scheduler_schedule_group" "sessions" {
  name = local.schedule_group_name
}

resource "aws_iam_role" "scheduler" {
  name        = "${local.name}-session-scheduler"
  description = "Assumed by EventBridge Scheduler to start the ${local.stop_document_name} automation at a session deadline."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EventBridgeScheduler"
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
      }
    }]
  })
}

resource "aws_iam_role_policy" "scheduler" {
  name = "start-stop-automation"
  role = aws_iam_role.scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "StartStopAutomation"
        Effect   = "Allow"
        Action   = "ssm:StartAutomationExecution"
        Resource = local.stop_definition_arns
      },
      {
        Sid       = "PassAutomationRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = aws_iam_role.stop_automation.arn
        Condition = { StringEquals = { "iam:PassedToService" = "ssm.amazonaws.com" } }
      },
    ]
  })
}

# --- Least-privilege policy for the operator's laptop (not attached here) ----------

locals {
  operator_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Identity"
        Effect   = "Allow"
        Action   = "sts:GetCallerIdentity"
        Resource = "*"
      },
      {
        Sid    = "Describe"
        Effect = "Allow"
        Action = [
          "ec2:DescribeInstances",
          "ec2:DescribeInstanceStatus",
          "ssm:DescribeInstanceInformation",
          "ssm:DescribeAutomationExecutions",
          "ssm:GetCommandInvocation",
          "ssm:ListCommandInvocations",
        ]
        Resource = "*"
      },
      {
        Sid       = "StartStopClusterInstances"
        Effect    = "Allow"
        Action    = ["ec2:StartInstances", "ec2:StopInstances"]
        Resource  = "arn:aws:ec2:${var.region}:${var.account_id}:instance/*"
        Condition = { StringEquals = local.cluster_tag_condition }
      },
      {
        Sid      = "SessionSchedules"
        Effect   = "Allow"
        Action   = ["scheduler:CreateSchedule", "scheduler:GetSchedule", "scheduler:DeleteSchedule"]
        Resource = local.schedule_arn_pattern
      },
      {
        Sid       = "PassSchedulerRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = aws_iam_role.scheduler.arn
        Condition = { StringEquals = { "iam:PassedToService" = "scheduler.amazonaws.com" } }
      },
      {
        Sid       = "PassAutomationRole"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = aws_iam_role.stop_automation.arn
        Condition = { StringEquals = { "iam:PassedToService" = "ssm.amazonaws.com" } }
      },
      {
        Sid      = "RunStopAutomation"
        Effect   = "Allow"
        Action   = "ssm:StartAutomationExecution"
        Resource = local.stop_definition_arns
      },
      {
        Sid      = "ReadStopAutomation"
        Effect   = "Allow"
        Action   = "ssm:GetAutomationExecution"
        Resource = "${local.ssm_arn_prefix}:automation-execution/*"
      },
      {
        Sid      = "RunCommandsOnCluster"
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = concat(local.cluster_instance_arns, [local.run_shell_document_arn])
      },
      {
        Sid      = "SessionStateAndLock"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:PutParameter", "ssm:DeleteParameter"]
        Resource = [local.session_parameter_arn, local.lock_parameter_arn]
      },
      {
        Sid      = "RootPassword"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:PutParameter"]
        Resource = local.root_password_parameter_arn
      },
      {
        Sid    = "PortForwardToControlAndPDNodes"
        Effect = "Allow"
        Action = "ssm:StartSession"
        Resource = concat([local.control_instance_arn, local.port_forward_doc_arn], [
          for key in local.tidb_role_keys.pd : aws_instance.node[key].arn
        ])
      },
      {
        Sid      = "ManageOwnSessions"
        Effect   = "Allow"
        Action   = ["ssm:TerminateSession", "ssm:ResumeSession"]
        Resource = "arn:aws:ssm:*:${var.account_id}:session/$${aws:userid}-*"
      },
    ]
  }
}

output "operator_policy_json" {
  description = "Least-privilege IAM policy (JSON) for lab operation and SSM port forwarding. Attach it to your operator user or role."
  value       = jsonencode(local.operator_policy)
}
