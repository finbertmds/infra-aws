variable "name_prefix" {
  type = string
}

variable "datasets" {
  description = "Job settings per dataset (built by the platform module from src/config/datasets/*.json)."
  type = map(object({
    runtime             = string
    load_mode           = string
    trigger             = string
    max_capacity        = number
    worker_type         = string
    number_of_workers   = number
    execution_class     = string
    timeout_minutes     = number
    max_retries         = number
    max_concurrent_runs = number
    hmac                = bool
  }))
}

variable "glue_role_arn" {
  type = string
}

variable "subnets" {
  description = "Private subnets: list of { id, availability_zone }."
  type        = list(object({ id = string, availability_zone = string }))
}

variable "security_group_id" {
  type = string
}

variable "etl_bucket_name" {
  type = string
}

variable "data_bucket_name" {
  type = string
}

variable "kms_key_arn" {
  type = string
}

variable "tidb_secret_arn" {
  type = string
}

variable "hmac_secret_arn" {
  type    = string
  default = ""
}

variable "tidb_ca_s3_uri" {
  description = "s3:// URI of the TiDB CA bundle (PEM). Empty: use the runtime trust store."
  type        = string
  default     = ""
}

variable "tidb_tls" {
  description = "Use TLS (with certificate and host name verification) to TiDB."
  type        = bool
  default     = true
}

variable "glue_version" {
  description = "Glue version for Spark jobs. 6.0 = Spark 4.1.1 / Python 3.13 (cheaper DPU-hour in Tokyo); 5.1 = Spark 3.5.6 / Python 3.11."
  type        = string
  default     = "6.0"
}

variable "python_shell_glue_version" {
  description = "Glue version attribute for Python Shell jobs (verify with the AWS console for Python 3.9)."
  type        = string
  default     = "3.0"
}

variable "python_shell_python_version" {
  type    = string
  default = "3.9"
}

variable "log_group_name" {
  type = string
}

variable "max_files_per_run" {
  description = "Upper bound of files one scheduled run picks up."
  type        = number
  default     = 200
}

variable "jobs_dir" {
  description = "Local directory with the Glue entry scripts."
  type        = string
}

variable "config_dir" {
  type = string
}

variable "sql_dir" {
  type = string
}

variable "dist_dir" {
  description = "Local directory with the packaged wheels (etl_framework + PyMySQL)."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}
