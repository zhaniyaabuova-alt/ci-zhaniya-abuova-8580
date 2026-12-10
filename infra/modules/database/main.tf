variable "prefix" { type = string }
variable "region" { type = string }
variable "zones" { type = list(string) }
variable "subnet_ids" { type = list(string) }
variable "primary_ip" { type = string }
variable "replica_ip" { type = string }
variable "security_group_id" { type = string }
variable "bucket_name" { type = string }
variable "retention_days" { type = number }
variable "host_pattern" { type = string }
variable "password_min_length" { type = number }
variable "password_require_symbol" { type = bool }

variable "instance_type" {
  type    = string
  default = "t3.small"
}

variable "data_disk_gb" {
  type    = number
  default = 10
}

# Learner Lab cannot create IAM roles, so the provided profile is used.
variable "instance_profile" {
  type    = string
  default = "LabInstanceProfile"
}

variable "db_name" {
  type    = string
  default = "boardgames"
}

locals {
  roles = {
    primary = { server_id = 1, subnet_index = 0 }
    replica = { server_id = 2, subnet_index = 1 }
  }
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd*/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# Separate encrypted data disk for MySQL (not the OS disk).
resource "aws_ebs_volume" "data" {
  for_each          = local.roles
  availability_zone = var.zones[each.value.subnet_index]
  size              = var.data_disk_gb
  type              = "gp3"
  encrypted         = true
  tags              = { Name = "${var.prefix}-db-${each.key}-data", Role = each.key }
}

# One launch template per DB role. The startup script is the user data:
# the VM comes up fully configured with no manual steps and no secrets inside.
resource "aws_launch_template" "db" {
  for_each               = local.roles
  name                   = "${var.prefix}-lt-db-${each.key}"
  image_id               = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  update_default_version = true

  iam_instance_profile {
    name = var.instance_profile
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 12
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-db-${each.key}", Project = var.prefix }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Project = var.prefix }
  }

  user_data = base64encode(templatefile("${path.module}/userdata.sh.tpl", {
    prefix         = var.prefix
    region         = var.region
    role           = each.key
    server_id      = each.value.server_id
    volume_id      = aws_ebs_volume.data[each.key].id
    primary_ip     = var.primary_ip
    bucket         = var.bucket_name
    retention_days = var.retention_days
    db_name        = var.db_name
    host_pattern   = var.host_pattern
    pw_length      = var.password_min_length
    special_count  = var.password_require_symbol ? 1 : 0
  }))
}

resource "aws_instance" "primary" {
  launch_template {
    id      = aws_launch_template.db["primary"].id
    version = aws_launch_template.db["primary"].latest_version
  }
  subnet_id                   = var.subnet_ids[0]
  private_ip                  = var.primary_ip
  vpc_security_group_ids      = [var.security_group_id]
  associate_public_ip_address = false
  tags                        = { Name = "${var.prefix}-db-primary", Role = "db-primary" }
}

resource "aws_instance" "replica" {
  launch_template {
    id      = aws_launch_template.db["replica"].id
    version = aws_launch_template.db["replica"].latest_version
  }
  subnet_id                   = var.subnet_ids[1]
  private_ip                  = var.replica_ip
  vpc_security_group_ids      = [var.security_group_id]
  associate_public_ip_address = false
  tags                        = { Name = "${var.prefix}-db-replica", Role = "db-replica" }
  depends_on                  = [aws_instance.primary]
}

# skip_destroy: on destroy the instance is terminated first (it depends on the
# volume through its user data), then the volume is deleted.
resource "aws_volume_attachment" "primary" {
  device_name  = "/dev/sdf"
  volume_id    = aws_ebs_volume.data["primary"].id
  instance_id  = aws_instance.primary.id
  skip_destroy = true
}

resource "aws_volume_attachment" "replica" {
  device_name  = "/dev/sdf"
  volume_id    = aws_ebs_volume.data["replica"].id
  instance_id  = aws_instance.replica.id
  skip_destroy = true
}

output "primary_private_ip" { value = aws_instance.primary.private_ip }
output "replica_private_ip" { value = aws_instance.replica.private_ip }
output "primary_instance_id" { value = aws_instance.primary.id }
output "replica_instance_id" { value = aws_instance.replica.id }
output "data_volume_ids" { value = { for k, v in aws_ebs_volume.data : k => v.id } }
