# k3s cluster for the app tier (variant: k3s-on-autoscaled-vms).
# One k3s server (fixed private IP) + an Auto Scaling Group of agents over 2 zones.
# Agents join at boot with the token from Secrets Manager (never hard-coded).

variable "prefix" { type = string }
variable "region" { type = string }
variable "app_subnet_ids" { type = list(string) }
variable "app_sg_id" { type = string }
variable "server_ip" { type = string }
variable "target_group_arn" { type = string }

variable "k3s_version" {
  type    = string
  default = "v1.35.10+k3s1"
}

variable "instance_type" {
  type    = string
  default = "t3.small"
}

variable "namespace" {
  type    = string
  default = "boardgames"
}

variable "agents_min" {
  type    = number
  default = 2
}

variable "agents_max" {
  type    = number
  default = 4
}

# Node CPU target for the ASG (variant: spiky -> target tracking).
# Below the 80% CPU alarm, so nodes are added before the alarm fires.
variable "node_cpu_target" {
  type    = number
  default = 60
}

# Learner Lab cannot create IAM roles, so the provided profile is used.
variable "instance_profile" {
  type    = string
  default = "LabInstanceProfile"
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

# ---------- container registry ----------
resource "aws_ecr_repository" "app" {
  name                 = "${var.prefix}-app"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true
  image_scanning_configuration {
    scan_on_push = true
  }
  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "keep the last 10 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 10 }
      action       = { type = "expire" }
    }]
  })
}

locals {
  registry = split("/", aws_ecr_repository.app.repository_url)[0]
  common = {
    prefix      = var.prefix
    region      = var.region
    k3s_version = var.k3s_version
    server_ip   = var.server_ip
    registry    = local.registry
    namespace   = var.namespace
  }
}

# ---------- shared launch template settings ----------
# hop limit 2: pods (one network hop further) can reach the instance role
# through IMDSv2, so the app reads S3 without access keys.
resource "aws_launch_template" "server" {
  name                   = "${var.prefix}-lt-k3s-server"
  image_id               = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  update_default_version = true

  iam_instance_profile {
    name = var.instance_profile
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-server", Role = "k3s-server", Project = var.prefix }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Project = var.prefix }
  }

  user_data = base64encode(templatefile("${path.module}/server.sh.tpl", local.common))
}

resource "aws_launch_template" "agent" {
  name                   = "${var.prefix}-lt-k3s-agent"
  image_id               = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  update_default_version = true
  vpc_security_group_ids = [var.app_sg_id]

  iam_instance_profile {
    name = var.instance_profile
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-agent", Role = "k3s-agent", Project = var.prefix }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Project = var.prefix }
  }

  user_data = base64encode(templatefile("${path.module}/agent.sh.tpl", local.common))
}

# ---------- k3s server ----------
resource "aws_instance" "server" {
  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }
  subnet_id                   = var.app_subnet_ids[0]
  private_ip                  = var.server_ip
  vpc_security_group_ids      = [var.app_sg_id]
  associate_public_ip_address = false
  tags                        = { Name = "${var.prefix}-k3s-server", Role = "k3s-server" }

  # A new user data version must not silently rebuild the control plane.
  lifecycle {
    ignore_changes = [launch_template, user_data]
  }
}

# ---------- k3s agents: Auto Scaling Group over 2 zones ----------
resource "aws_autoscaling_group" "agents" {
  name                      = "${var.prefix}-asg-k3s-agents"
  min_size                  = var.agents_min
  max_size                  = var.agents_max
  desired_capacity          = var.agents_min
  vpc_zone_identifier       = var.app_subnet_ids
  target_group_arns         = [var.target_group_arn]
  health_check_type         = "EC2"
  health_check_grace_period = 300
  default_instance_warmup   = 300

  launch_template {
    id      = aws_launch_template.agent.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "${var.prefix}-k3s-agent"
    propagate_at_launch = true
  }

  tag {
    key                 = "Project"
    value               = var.prefix
    propagate_at_launch = true
  }

  lifecycle {
    ignore_changes = [desired_capacity] # the scaling policy owns it
  }

  depends_on = [aws_instance.server]
}

resource "aws_autoscaling_policy" "agents_cpu" {
  name                   = "${var.prefix}-agents-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.agents.name
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.node_cpu_target
  }
}

output "ecr_repository_url" { value = aws_ecr_repository.app.repository_url }
output "server_instance_id" { value = aws_instance.server.id }
output "server_private_ip" { value = aws_instance.server.private_ip }
output "agents_asg_name" { value = aws_autoscaling_group.agents.name }
