###############################################################################
# Glue: artifacts on S3, security configuration, network connections and one job per
# dataset. All jobs share two generic scripts; behaviour comes from the dataset config.
###############################################################################

locals {
  etl_s3        = "s3://${var.etl_bucket_name}"
  library_files = sort(tolist(fileset(var.dist_dir, "*.whl")))
  library_uris  = join(",", [for f in local.library_files : "${local.etl_s3}/libraries/${f}"])
  scripts = {
    python_shell = "python_shell_ingest.py"
    spark        = "spark_ingest.py"
  }
  connection_names = [for c in aws_glue_connection.network : c.name]
}

# ----------------------------------------------------------------------------- artifacts

resource "aws_s3_object" "script" {
  for_each    = local.scripts
  bucket      = var.etl_bucket_name
  key         = "scripts/${each.value}"
  source      = "${var.jobs_dir}/${each.value}"
  source_hash = filemd5("${var.jobs_dir}/${each.value}")
  tags        = var.tags
}

resource "aws_s3_object" "library" {
  for_each    = toset(local.library_files)
  bucket      = var.etl_bucket_name
  key         = "libraries/${each.value}"
  source      = "${var.dist_dir}/${each.value}"
  source_hash = filemd5("${var.dist_dir}/${each.value}")
  tags        = var.tags
}

resource "aws_s3_object" "config" {
  for_each     = fileset(var.config_dir, "*.json")
  bucket       = var.etl_bucket_name
  key          = "config/datasets/${each.value}"
  source       = "${var.config_dir}/${each.value}"
  source_hash  = filemd5("${var.config_dir}/${each.value}")
  content_type = "application/json"
  tags         = var.tags
}

resource "aws_s3_object" "sql" {
  for_each    = fileset(var.sql_dir, "**/*.sql")
  bucket      = var.etl_bucket_name
  key         = "sql/${each.value}"
  source      = "${var.sql_dir}/${each.value}"
  source_hash = filemd5("${var.sql_dir}/${each.value}")
  tags        = var.tags
}

# ----------------------------------------------------------------------------- security

resource "aws_glue_security_configuration" "this" {
  name = "${var.name_prefix}-etl"
  encryption_configuration {
    cloudwatch_encryption {
      cloudwatch_encryption_mode = "SSE-KMS"
      kms_key_arn                = var.kms_key_arn
    }
    job_bookmarks_encryption {
      job_bookmarks_encryption_mode = "CSE-KMS"
      kms_key_arn                   = var.kms_key_arn
    }
    s3_encryption {
      s3_encryption_mode = "SSE-KMS"
      kms_key_arn        = var.kms_key_arn
    }
  }
}

# One NETWORK connection per private subnet/AZ; Glue picks one that has free IPs.
resource "aws_glue_connection" "network" {
  for_each        = { for i, s in var.subnets : tostring(i) => s }
  name            = "${var.name_prefix}-net-${each.value.availability_zone}"
  connection_type = "NETWORK"
  physical_connection_requirements {
    availability_zone      = each.value.availability_zone
    subnet_id              = each.value.id
    security_group_id_list = [var.security_group_id]
  }
  tags = var.tags
}

# ----------------------------------------------------------------------------- jobs

resource "aws_glue_job" "this" {
  for_each = var.datasets

  name                   = "${var.name_prefix}-${replace(each.key, "_", "-")}"
  description            = "Ingest dataset ${each.key} (${each.value.load_mode}) into TiDB"
  role_arn               = var.glue_role_arn
  connections            = local.connection_names
  security_configuration = aws_glue_security_configuration.this.name
  timeout                = each.value.timeout_minutes
  max_retries            = each.value.max_retries # 0: retries are decided by Step Functions / operators

  glue_version      = each.value.runtime == "spark" ? var.glue_version : var.python_shell_glue_version
  max_capacity      = each.value.runtime == "python_shell" ? each.value.max_capacity : null
  worker_type       = each.value.runtime == "spark" ? each.value.worker_type : null
  number_of_workers = each.value.runtime == "spark" ? each.value.number_of_workers : null
  execution_class   = each.value.runtime == "spark" ? each.value.execution_class : null

  command {
    name            = each.value.runtime == "spark" ? "glueetl" : "pythonshell"
    python_version  = each.value.runtime == "spark" ? "3" : var.python_shell_python_version
    script_location = "${local.etl_s3}/${aws_s3_object.script[each.value.runtime].key}"
  }

  execution_property {
    max_concurrent_runs = each.value.max_concurrent_runs
  }

  # Arguments the workflow may NOT override (job identity, data location, credentials).
  non_overridable_arguments = merge({
    "--DATASET"        = each.key
    "--CONFIG_URI"     = "${local.etl_s3}/config/datasets/"
    "--DATA_BUCKET"    = var.data_bucket_name
    "--SECRET_ID"      = var.tidb_secret_arn
    "--HMAC_SECRET_ID" = each.value.hmac ? var.hmac_secret_arn : "none"
    "--TIDB_CA_URI"    = var.tidb_ca_s3_uri == "" ? "none" : var.tidb_ca_s3_uri
    },
    # The job uses TLS unless told otherwise, so the argument exists only when TLS is off.
    var.tidb_tls ? {} : { "--TIDB_TLS" = "false" },
  )

  default_arguments = merge(
    {
      "--job-language"     = "python"
      "--extra-py-files"   = local.library_uris
      "--TempDir"          = "s3://${var.data_bucket_name}/temp/glue/${each.key}/"
      "--S3_KEY"           = "none"
      "--S3_VERSION_ID"    = "none"
      "--TRIGGER"          = each.value.trigger
      "--FORCE_RERUN"      = "false"
      "--SFN_EXECUTION_ID" = "manual"
      "--LOCK_TTL_MINUTES" = tostring(each.value.timeout_minutes + 15)
      "--MAX_FILES"        = tostring(var.max_files_per_run)
    },
    each.value.runtime == "spark" ? {
      "--enable-continuous-cloudwatch-log" = "true"
      "--continuous-log-logGroup"          = var.log_group_name
      "--enable-metrics"                   = "true"
      "--enable-observability-metrics"     = "true"
      "--enable-spark-ui"                  = "false"
      } : {
      "library-set" = "analytics" # pyarrow for parquet sources (Python Shell)
    },
  )

  tags = merge(var.tags, { Dataset = each.key, Runtime = each.value.runtime })

  lifecycle {
    precondition {
      condition     = length(local.library_files) > 0
      error_message = "No wheels in dist/. Run scripts/package-library.sh (or .ps1 on Windows) before terraform plan."
    }
  }

  depends_on = [aws_s3_object.library, aws_s3_object.config]
}
