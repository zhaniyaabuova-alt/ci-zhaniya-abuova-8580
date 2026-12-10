variable "region" { type = string }
variable "zones" { type = list(string) }
variable "theme" { type = string }
variable "resource_prefix" { type = string }
variable "vpc_cidr" { type = string }
variable "traffic_pattern" { type = string }
variable "rpo" { type = string }
variable "rto" { type = string }
variable "monthly_budget_usd" { type = number }
variable "db_engine" { type = string }
variable "clickhouse_required" { type = bool }
variable "cluster" { type = string }
variable "hpa_cpu_target" { type = number }
variable "password_min_length" { type = number }
variable "password_require_symbol" { type = bool }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }
variable "backup_retention_days" { type = number }

# Email for alarm notifications. Not in terraform.tfvars (the repo is public):
#   terraform apply -var alert_email=you@example.com
variable "alert_email" {
  type    = string
  default = ""
}
