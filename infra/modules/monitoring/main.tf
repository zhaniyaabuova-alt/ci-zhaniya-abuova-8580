# Monitoring: SNS topic for alerts, CloudWatch alarms with my variant thresholds, one dashboard.
#   alert_cpu_pct = 80, alert_5xx_per_min = 5 (terraform.tfvars)

variable "prefix" { type = string }
variable "region" { type = string }
variable "alb_arn_suffix" { type = string }
variable "tg_arn_suffix" { type = string }
variable "asg_name" { type = string }
variable "k3s_server_id" { type = string }
variable "db_primary_id" { type = string }
variable "db_replica_id" { type = string }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }

# Not committed: pass it with -var alert_email=you@example.com (empty = no email subscription)
variable "alert_email" {
  type    = string
  default = ""
}

variable "p95_latency_seconds" {
  type    = number
  default = 1
}

resource "aws_sns_topic" "alerts" {
  name = "${var.prefix}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  alb_dims = { LoadBalancer = var.alb_arn_suffix }
  tg_dims  = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.tg_arn_suffix }
  actions  = [aws_sns_topic.alerts.arn]
}

# 1. CPU of the k3s agents above alert_cpu_pct (variant: 80 %)
resource "aws_cloudwatch_metric_alarm" "agents_cpu" {
  alarm_name          = "${var.prefix}-agents-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "Average CPU of the k3s agent group is above ${var.alert_cpu_pct}% (variant alert_cpu_pct)"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { AutoScalingGroupName = var.asg_name }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 1b. same threshold for the k3s server and the two DB servers
resource "aws_cloudwatch_metric_alarm" "vm_cpu" {
  for_each = {
    k3s-server = var.k3s_server_id
    db-primary = var.db_primary_id
    db-replica = var.db_replica_id
  }
  alarm_name          = "${var.prefix}-${each.key}-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "CPU of ${each.key} is above ${var.alert_cpu_pct}%"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 2. 5xx answers (from the ALB itself + from the targets) above alert_5xx_per_min (variant: 5)
resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${var.prefix}-5xx-above-${var.alert_5xx_per_min}-per-min"
  alarm_description   = "More than ${var.alert_5xx_per_min} HTTP 5xx per minute (variant alert_5xx_per_min)"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions

  metric_query {
    id          = "total"
    expression  = "FILL(elb, 0) + FILL(target, 0)"
    label       = "5xx per minute"
    return_data = true
  }
  metric_query {
    id = "elb"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = local.alb_dims
      period      = 60
      stat        = "Sum"
    }
  }
  metric_query {
    id = "target"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = local.alb_dims
      period      = 60
      stat        = "Sum"
    }
  }
}

# 3. unhealthy targets behind the ALB (/readyz failing)
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "${var.prefix}-unhealthy-targets"
  alarm_description   = "At least one k3s node fails the /readyz health check"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = local.tg_dims
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 4. p95 latency
resource "aws_cloudwatch_metric_alarm" "p95_latency" {
  alarm_name          = "${var.prefix}-p95-latency-above-${var.p95_latency_seconds}s"
  alarm_description   = "p95 target response time above ${var.p95_latency_seconds} s for 3 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = local.alb_dims
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 3
  threshold           = var.p95_latency_seconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.prefix}-dashboard"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title = "ALB requests and 5xx (per minute)", region = var.region, view = "timeSeries", stat = "Sum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
            [".", "HTTPCode_Target_5XX_Count", ".", "."],
            [".", "HTTPCode_ELB_5XX_Count", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title = "ALB latency p50 / p95 (s)", region = var.region, view = "timeSeries", period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p50" }],
            ["...", { stat = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title = "Healthy / unhealthy k3s nodes behind the ALB", region = var.region, view = "timeSeries", stat = "Maximum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix],
            [".", "UnHealthyHostCount", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title = "CPU % (agents group, k3s server, DB servers)", region = var.region, view = "timeSeries", stat = "Average", period = 300
          metrics = [
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name, { label = "k3s agents (ASG)" }],
            ["AWS/EC2", "CPUUtilization", "InstanceId", var.k3s_server_id, { label = "k3s server" }],
            ["AWS/EC2", "CPUUtilization", "InstanceId", var.db_primary_id, { label = "db primary" }],
            ["AWS/EC2", "CPUUtilization", "InstanceId", var.db_replica_id, { label = "db replica" }],
          ]
          annotations = { horizontal = [{ value = var.alert_cpu_pct, label = "alarm ${var.alert_cpu_pct}%" }] }
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 12, height = 6
        properties = {
          title = "k3s agents in the Auto Scaling Group", region = var.region, view = "timeSeries", stat = "Average", period = 60
          metrics = [
            ["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", var.asg_name],
            [".", "GroupDesiredCapacity", ".", "."],
          ]
        }
      },
      {
        type = "alarm", x = 12, y = 12, width = 12, height = 6
        properties = {
          title = "Alarms"
          alarms = concat(
            [aws_cloudwatch_metric_alarm.agents_cpu.arn, aws_cloudwatch_metric_alarm.http_5xx.arn,
            aws_cloudwatch_metric_alarm.unhealthy_targets.arn, aws_cloudwatch_metric_alarm.p95_latency.arn],
            [for a in aws_cloudwatch_metric_alarm.vm_cpu : a.arn]
          )
        }
      },
    ]
  })
}

output "sns_topic_arn" { value = aws_sns_topic.alerts.arn }
output "dashboard_name" { value = aws_cloudwatch_dashboard.main.dashboard_name }
