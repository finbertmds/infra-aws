###############################################################################
# Orchestration: one generic Step Functions workflow, one EventBridge rule per
# event-driven dataset (S3 Object Created under raw/<dataset>/), one Scheduler schedule
# per schedule-driven dataset.
###############################################################################

locals {
  event_datasets    = { for k, v in var.datasets : k => v if v.trigger == "event" }
  schedule_datasets = { for k, v in var.datasets : k => v if v.trigger == "schedule" }
}

resource "aws_sfn_state_machine" "ingest" {
  name     = "${var.name_prefix}-ingest"
  role_arn = var.states_role_arn
  type     = "STANDARD" # .sync integration, exactly-once workflow semantics, 1 year history

  definition = templatefile(var.definition_file, {
    sns_topic_arn            = var.sns_topic_arn
    name_prefix              = var.name_prefix
    workflow_timeout_seconds = var.workflow_timeout_seconds
    max_lock_retries         = var.max_lock_retries
    lock_retry_wait_seconds  = var.lock_retry_wait_seconds
  })

  logging_configuration {
    log_destination        = "${var.sfn_log_group_arn}:*"
    include_execution_data = false # inputs contain S3 keys only, but keep logs minimal
    level                  = "ERROR"
  }

  tags = var.tags
}

# ----------------------------------------------------------------------------- S3 events

resource "aws_cloudwatch_event_rule" "s3_object_created" {
  for_each    = local.event_datasets
  name        = "${var.name_prefix}-s3-${replace(each.key, "_", "-")}"
  description = "New object under ${each.value.prefix} -> ingest workflow"
  state       = var.enable_triggers ? "ENABLED" : "DISABLED"
  event_pattern = jsonencode({
    source        = ["aws.s3"]
    "detail-type" = ["Object Created"]
    detail = {
      bucket = { name = [var.data_bucket_name] }
      object = {
        key = length(each.value.suffixes) > 0 ? [
          for s in each.value.suffixes : { wildcard = "${each.value.prefix}*${s}" }
        ] : [{ prefix = each.value.prefix }]
      }
    }
  })
  tags = var.tags
}

resource "aws_cloudwatch_event_target" "s3_object_created" {
  for_each = local.event_datasets
  rule     = aws_cloudwatch_event_rule.s3_object_created[each.key].name
  arn      = aws_sfn_state_machine.ingest.arn
  role_arn = var.events_role_arn

  input_transformer {
    input_paths = {
      key     = "$.detail.object.key"
      version = "$.detail.object.version-id"
    }
    input_template = <<-EOT
      {
        "dataset": "${each.key}",
        "job_name": "${each.value.job_name}",
        "s3_key": <key>,
        "s3_version_id": <version>,
        "trigger": "event",
        "force_rerun": "false"
      }
    EOT
  }

  retry_policy {
    maximum_event_age_in_seconds = 86400
    maximum_retry_attempts       = 20
  }

  dead_letter_config {
    arn = var.dlq_arn
  }
}

# ----------------------------------------------------------------------------- schedules

resource "aws_scheduler_schedule_group" "this" {
  count = length(local.schedule_datasets) > 0 ? 1 : 0
  name  = "${var.name_prefix}-etl"
  tags  = var.tags
}

resource "aws_scheduler_schedule" "dataset" {
  for_each                     = local.schedule_datasets
  name                         = "${var.name_prefix}-${replace(each.key, "_", "-")}"
  group_name                   = aws_scheduler_schedule_group.this[0].name
  schedule_expression          = each.value.schedule_expression
  schedule_expression_timezone = each.value.timezone
  state                        = var.enable_triggers ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_sfn_state_machine.ingest.arn
    role_arn = var.scheduler_role_arn
    input = jsonencode({
      dataset       = each.key
      job_name      = each.value.job_name
      s3_key        = "none"
      s3_version_id = "none"
      trigger       = "schedule"
      force_rerun   = "false"
    })
    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 5
    }
    dead_letter_config {
      arn = var.dlq_arn
    }
  }
}
