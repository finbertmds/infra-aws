variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "target_port" {
  type    = number
  default = 8000
}

variable "health_check_path" {
  type    = string
  default = "/healthz"
}

variable "idle_timeout" {
  description = "Seconds; must exceed the SSE heartbeat interval."
  type        = number
  default     = 120
}

variable "deletion_protection" {
  type    = bool
  default = false
}
