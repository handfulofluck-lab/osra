# --- Waiting questions of computers (#2354) ---------------------------------------------------------
# A computer's question for commands may stay open for up to 50 s (services/api/src/lib/commandWait.ts), so
# that a Lock arrives within seconds. A load balancer would count that as a 50 s answer. So these questions
# get target groups of their own, on the same tasks: the answer-time alarm keeps watching ordinary work, and
# a leaving task gets 60 s to finish its open questions.
#
# Off unless api_command_wait_max_open is set: then nothing here exists and the API lets nobody wait.

locals {
  command_wait_enabled = var.api_command_wait_max_open > 0

  # One target group belongs to one load balancer, so each gets its own.
  command_wait_hosts = local.command_wait_enabled ? merge(
    { main = "${local.name_prefix}-wait" },
    local.device_host_enabled ? { devices = "${local.name_prefix}-dev-wait" } : {},
  ) : {}
}

resource "aws_lb_target_group" "command_wait" {
  for_each = local.command_wait_hosts

  name        = each.value
  port        = 3000
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.main.id

  # Longer than the longest wait: when it ends, the load balancer cuts what is still open.
  deregistration_delay = 60

  # The same as aws_lb_target_group.api: a task that any group calls unhealthy is replaced.
  health_check {
    enabled             = true
    path                = "/health/ready"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 6
  }

  tags = {
    Name = each.value
  }
}

# Only this one question, and only with the word: the same path without it stays ordinary work.
resource "aws_lb_listener_rule" "command_wait" {
  for_each = local.command_wait_hosts

  listener_arn = (
    each.key == "devices" ? aws_lb_listener.devices_https[0].arn :
    local.https_enabled ? aws_lb_listener.https[0].arn : aws_lb_listener.http.arn
  )
  priority = 5

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.command_wait[each.key].arn
  }

  condition {
    path_pattern {
      values = ["/v1/devices/*/commands"]
    }
  }

  condition {
    http_request_method {
      values = ["GET"]
    }
  }

  condition {
    query_string {
      key   = "wait"
      value = "1"
    }
  }
}

# These questions no longer count in the ordinary groups, so the service scales on their number too. How long
# they stay open plays no part.
resource "aws_appautoscaling_policy" "requests_command_wait" {
  for_each = var.api_service_enabled ? local.command_wait_hosts : {}

  name               = "${local.name_prefix}-api-requests-wait-${each.key}"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = "ecs"
  scalable_dimension = "ecs:service:DesiredCount"
  resource_id        = aws_appautoscaling_target.ecs[0].resource_id

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${each.key == "devices" ? aws_lb.devices[0].arn_suffix : aws_lb.main.arn_suffix}/${aws_lb_target_group.command_wait[each.key].arn_suffix}"
    }
    target_value       = var.api_requests_per_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}
