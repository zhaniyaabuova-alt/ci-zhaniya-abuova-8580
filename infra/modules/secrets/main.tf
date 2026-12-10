terraform {
  required_providers {
    random = { source = "hashicorp/random" }
  }
}

variable "prefix" { type = string }
variable "password_length" { type = number }
variable "require_symbol" { type = bool }

# Database passwords: follow the variant password policy.
resource "random_password" "db" {
  for_each         = toset(["mysql-root", "db-admin", "db-app-rw", "db-app-ro", "db-replication"])
  length           = var.password_length
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  special          = var.require_symbol
  min_special      = var.require_symbol ? 2 : 0
  override_special = "!#%*_=+-"
}

# Long random keys for the app and for joining the k3s cluster.
resource "random_password" "key" {
  for_each = toset(["app-secret-key", "k3s-token"])
  length   = 48
  special  = false
}

locals {
  names = ["mysql-root", "db-admin", "db-app-rw", "db-app-ro", "db-replication", "app-secret-key", "k3s-token"]
}

resource "aws_secretsmanager_secret" "this" {
  for_each                = toset(local.names)
  name                    = "${var.prefix}/${each.key}"
  recovery_window_in_days = 0 # allows destroy and apply again with the same names
}

resource "aws_secretsmanager_secret_version" "this" {
  for_each      = toset(local.names)
  secret_id     = aws_secretsmanager_secret.this[each.key].id
  secret_string = merge(random_password.db, random_password.key)[each.key].result
}
