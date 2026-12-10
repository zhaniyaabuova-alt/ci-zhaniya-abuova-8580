# Application Load Balancer in 2 zones -> k3s Traefik ingress (NodePort 30080).
# HTTPS with a self-signed certificate imported into ACM (no domain in the lab).
terraform {
  required_providers {
    tls = { source = "hashicorp/tls" }
  }
}

variable "prefix" { type = string }
variable "vpc_id" { type = string }
variable "public_subnet_ids" { type = list(string) }
variable "lb_sg_id" { type = string }

variable "node_port" {
  type    = number
  default = 30080
}

resource "aws_lb" "this" {
  name                       = substr("${var.prefix}-alb", 0, 32)
  load_balancer_type         = "application"
  internal                   = false
  subnets                    = var.public_subnet_ids
  security_groups            = [var.lb_sg_id]
  drop_invalid_header_fields = true
  idle_timeout               = 60
  tags                       = { Name = "${var.prefix}-alb" }
}

resource "aws_lb_target_group" "nodes" {
  name                 = substr("${var.prefix}-tg", 0, 32)
  port                 = var.node_port
  protocol             = "HTTP"
  target_type          = "instance"
  vpc_id               = var.vpc_id
  deregistration_delay = 30

  health_check {
    path                = "/readyz"
    port                = "traffic-port"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

# Self-signed certificate: browsers show a warning; a real domain + ACM-issued cert removes it.
resource "tls_private_key" "this" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "this" {
  private_key_pem       = tls_private_key.this.private_key_pem
  validity_period_hours = 24 * 90
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  dns_names             = [aws_lb.this.dns_name]
  subject {
    common_name  = aws_lb.this.dns_name
    organization = var.prefix
  }
}

resource "aws_acm_certificate" "this" {
  private_key      = tls_private_key.this.private_key_pem
  certificate_body = tls_self_signed_cert.this.cert_pem
  tags             = { Name = "${var.prefix}-self-signed" }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.this.arn
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.nodes.arn
  }
}

output "alb_dns_name" { value = aws_lb.this.dns_name }
output "alb_arn_suffix" { value = aws_lb.this.arn_suffix }
output "target_group_arn" { value = aws_lb_target_group.nodes.arn }
output "target_group_arn_suffix" { value = aws_lb_target_group.nodes.arn_suffix }
