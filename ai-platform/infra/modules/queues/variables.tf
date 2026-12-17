variable "name" {
  type = string
}

variable "queues" {
  description = "Logical queue name => settings. Keys must match the app's QUEUE_URL_<KEY> names."
  type = map(object({
    visibility_timeout = optional(number, 120)
    retention_seconds  = optional(number, 345600)
    max_receive_count  = optional(number, 5)
  }))
}
