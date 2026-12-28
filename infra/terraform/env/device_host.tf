# --- Device hostname without WAF (#1398) ----------------------------------------------------------
# WAF bills every request reaching the load balancer it guards, and ~90% of our requests are routine
# child-device check-ins (load test #1281). Those already carry a signed device token, and the API rate-
# limits them per device (lib/rateLimits.ts globalRateLimitKey). So they get their own hostname
# (devices.<api domain>) on a second ALB with no web ACL. It forwards ONLY the routine check-in routes;
# everything else, sign-in, signup, pairing and every parent route included, answers 404 there and
# stays on the main hostname behind the WAF.
#
# Apps read the device base URL from config and fall back to the main hostname, so builds without it
# keep working. Off by default; needs release mode (certificate + DNS) because it serves HTTPS only.

locals {
  device_host_enabled = var.device_hostname_enabled && local.https_enabled && local.dns_record_enabled
  device_domain_name  = local.domain_name == "" ? "" : "devices.${local.domain_name}"

  # An ALB rule allows 5 condition values in total (paths + methods), so the routes are split into groups.
  # Keep in step with services/api/src/lib/requestLog.ts ROUTINE_DEVICE_ROUTES.
  device_route_groups = {
    command-poll = {
      priority = 10
      paths    = ["/v1/devices/*/commands"]
      methods  = ["GET"]
    }
    device-reports = {
      priority = 20
      paths    = ["/v1/devices/*/telemetry", "/v1/devices/*/activity", "/v1/devices/*/apps"]
      methods  = ["POST"]
    }
    location-social = {
      priority = 30
      paths    = ["/v1/location/ping", "/v1/social/scan", "/v1/social/context"]
      methods  = ["POST"]
    }
    content-events = {
      priority = 40
      paths    = ["/v1/content/search-event", "/v1/content/youtube-watch"]
      methods  = ["POST"]
    }
    # GET only: PUT/PATCH on rules are parent actions and stay behind the WAF.
    device-reads = {
      priority = 50
      paths    = ["/v1/rules/*", "/v1/blocklists", "/v1/blocklists/"]
      methods  = ["GET"]
    }
  }
}

resource "aws_acm_certificate" "devices" {
  count = local.device_host_enabled ? 1 : 0

  domain_name       = local.device_domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = {
    Name = "${local.name_prefix}-devices"
  }
}

# One name on the certificate, so one validation record. A static count, not a for_each over
# domain_validation_options: those are only known after the certificate exists.
resource "aws_route53_record" "devices_cert_validation" {
  count = local.device_host_enabled ? 1 : 0

  zone_id         = local.hosted_zone_id
  name            = tolist(aws_acm_certificate.devices[0].domain_validation_options)[0].resource_record_name
  type            = tolist(aws_acm_certificate.devices[0].domain_validation_options)[0].resource_record_type
  records         = [tolist(aws_acm_certificate.devices[0].domain_validation_options)[0].resource_record_value]
  ttl             = 60
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "devices" {
  count = local.device_host_enabled ? 1 : 0

  certificate_arn         = aws_acm_certificate.devices[0].arn
  validation_record_fqdns = [for r in aws_route53_record.devices_cert_validation : r.fqdn]
}

resource "aws_lb" "devices" {
  count = local.device_host_enabled ? 1 : 0

  name               = "${local.name_prefix}-dev-alb"
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  # Device calls are short requests; no WebSocket here (the parent live view stays on the main host).
  idle_timeout = 60

  enable_deletion_protection = var.alb_deletion_protection
  drop_invalid_header_fields = true

  # No access logs, same reason as aws_lb.main (#782): URLs can carry credentials.
  # Deliberately NO aws_wafv2_web_acl_association: that is the point of this ALB.

  tags = {
    Name = "${local.name_prefix}-dev-alb"
  }
}

resource "aws_lb_target_group" "devices" {
  count = local.device_host_enabled ? 1 : 0

  name        = "${local.name_prefix}-dev"
  port        = 3000
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.main.id

  deregistration_delay = 30

  health_check {
    enabled             = true
    path                = "/health"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name = "${local.name_prefix}-dev"
  }
}

resource "aws_lb_listener" "devices_https" {
  count = local.device_host_enabled ? 1 : 0

  load_balancer_arn = aws_lb.devices[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.devices[0].certificate_arn

  # Anything not listed below: 404, so this hostname can never reach sign-in, pairing or parent routes.
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "application/json"
      message_body = "{\"error\":\"not_found\"}"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "devices" {
  for_each = local.device_host_enabled ? local.device_route_groups : {}

  listener_arn = aws_lb_listener.devices_https[0].arn
  priority     = each.value.priority

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.devices[0].arn
  }

  condition {
    path_pattern {
      values = each.value.paths
    }
  }

  condition {
    http_request_method {
      values = each.value.methods
    }
  }
}

resource "aws_route53_record" "devices" {
  count = local.device_host_enabled ? 1 : 0

  zone_id = local.hosted_zone_id
  name    = local.device_domain_name
  type    = "A"

  alias {
    name                   = aws_lb.devices[0].dns_name
    zone_id                = aws_lb.devices[0].zone_id
    evaluate_target_health = false
  }
}

# Device traffic no longer reaches the main target group, so scale on it too: target tracking policies
# combine, and the service scales out when either says so.
resource "aws_appautoscaling_policy" "requests_devices" {
  count = var.api_service_enabled && local.device_host_enabled ? 1 : 0

  name               = "${local.name_prefix}-api-requests-devices"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = "ecs"
  scalable_dimension = "ecs:service:DesiredCount"
  resource_id        = aws_appautoscaling_target.ecs[0].resource_id

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.devices[0].arn_suffix}/${aws_lb_target_group.devices[0].arn_suffix}"
    }
    target_value       = 1000
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}
