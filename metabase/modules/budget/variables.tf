variable "name_prefix" {
  description = "Prefix for resource names, {project}-{environment}. Also the Stack tag value."
  type        = string
}

variable "monthly_budget_usd" {
  description = "Monthly budget in USD."
  type        = number
}

variable "alert_emails" {
  description = "Budget notification recipients (max 10)."
  type        = list(string)
}

variable "alert_thresholds" {
  description = "Actual-spend percentages that notify. 100% actual and 100% forecast always notify."
  type        = list(number)
}
