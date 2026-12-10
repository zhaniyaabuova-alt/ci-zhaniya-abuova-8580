terraform {
  required_version = ">= 1.5"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 5.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
    tls    = { source = "hashicorp/tls", version = "~> 4.0" }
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

module "database" {
  source                  = "./modules/database"
  prefix                  = var.resource_prefix
  region                  = var.region
  zones                   = var.zones
  subnet_ids              = module.network.db_subnet_ids
  primary_ip              = cidrhost(cidrsubnet(var.vpc_cidr, 8, 21), 10)
  replica_ip              = cidrhost(cidrsubnet(var.vpc_cidr, 8, 22), 10)
  security_group_id       = module.security.db_sg_id
  bucket_name             = module.storage.bucket_name
  retention_days          = var.backup_retention_days
  host_pattern            = "${join(".", slice(split(".", cidrhost(var.vpc_cidr, 0)), 0, 2))}.%"
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol

  # NAT, routes, secrets and the bucket must exist before the VMs boot.
  depends_on = [module.network, module.security, module.storage, module.secrets]
}

module "lb" {
  source            = "./modules/lb"
  prefix            = var.resource_prefix
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids
  lb_sg_id          = module.security.lb_sg_id
}

module "cluster" {
  source           = "./modules/cluster"
  prefix           = var.resource_prefix
  region           = var.region
  app_subnet_ids   = module.network.app_subnet_ids
  app_sg_id        = module.security.app_sg_id
  server_ip        = cidrhost(cidrsubnet(var.vpc_cidr, 8, 11), 10)
  target_group_arn = module.lb.target_group_arn

  # NAT, routes and the join token must exist before the nodes boot.
  depends_on = [module.network, module.security, module.secrets]
}

module "monitoring" {
  source            = "./modules/monitoring"
  prefix            = var.resource_prefix
  region            = var.region
  alb_arn_suffix    = module.lb.alb_arn_suffix
  tg_arn_suffix     = module.lb.target_group_arn_suffix
  asg_name          = module.cluster.agents_asg_name
  k3s_server_id     = module.cluster.server_instance_id
  db_primary_id     = module.database.primary_instance_id
  db_replica_id     = module.database.replica_instance_id
  alert_cpu_pct     = var.alert_cpu_pct
  alert_5xx_per_min = var.alert_5xx_per_min
  alert_email       = var.alert_email
}
