terraform {
  required_version = ">= 1.5"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 5.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = var.resource_prefix }
  }
}

module "network" {
  source       = "./modules/network"
  prefix       = var.resource_prefix
  vpc_cidr     = var.vpc_cidr
  zones        = var.zones
  public_cidrs = [for i in [1, 2] : cidrsubnet(var.vpc_cidr, 8, i)]
  app_cidrs    = [for i in [11, 12] : cidrsubnet(var.vpc_cidr, 8, i)]
  db_cidrs     = [for i in [21, 22] : cidrsubnet(var.vpc_cidr, 8, i)]
}

module "security" {
  source = "./modules/security"
  prefix = var.resource_prefix
  vpc_id = module.network.vpc_id
}

module "storage" {
  source         = "./modules/storage"
  prefix         = var.resource_prefix
  retention_days = var.backup_retention_days
}

module "secrets" {
  source          = "./modules/secrets"
  prefix          = var.resource_prefix
  password_length = max(var.password_min_length, 24)
  require_symbol  = var.password_require_symbol
}
