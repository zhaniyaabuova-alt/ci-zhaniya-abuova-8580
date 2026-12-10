variable "prefix" { type = string }
variable "vpc_id" { type = string }

resource "aws_security_group" "lb" {
  name        = "${var.prefix}-lb"
  description = "Load balancer: HTTP and HTTPS from the internet"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-lb" }
}

resource "aws_security_group" "app" {
  name        = "${var.prefix}-app"
  description = "k3s nodes: traffic from the load balancer and each other"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-app" }
}

resource "aws_security_group" "db" {
  name        = "${var.prefix}-db"
  description = "MySQL: only from app nodes and the other DB server"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-db" }
}

resource "aws_vpc_security_group_ingress_rule" "lb_web" {
  for_each          = toset(["80", "443"])
  security_group_id = aws_security_group.lb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}

resource "aws_vpc_security_group_egress_rule" "lb_to_app" {
  security_group_id            = aws_security_group.lb.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

resource "aws_vpc_security_group_ingress_rule" "app_from_lb" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.lb.id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

resource "aws_vpc_security_group_ingress_rule" "app_self" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}

resource "aws_vpc_security_group_ingress_rule" "db_replication" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}

# Outbound is needed for updates, SSM and AWS APIs (through NAT).
resource "aws_vpc_security_group_egress_rule" "out" {
  for_each          = { app = aws_security_group.app.id, db = aws_security_group.db.id }
  security_group_id = each.value
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

output "lb_sg_id" { value = aws_security_group.lb.id }
output "app_sg_id" { value = aws_security_group.app.id }
output "db_sg_id" { value = aws_security_group.db.id }
