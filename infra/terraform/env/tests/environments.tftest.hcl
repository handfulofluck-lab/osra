# Plan-only checks with a mocked AWS provider (#714): no credentials, no state, runs in CI.
# They pin what each environment's settings turn into, so a later edit cannot quietly weaken production
# or change what staging creates.

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["zone-a", "zone-b", "zone-c"]
    }
  }

  # The provider checks ARN syntax even against a mock, so the ARNs other resources consume need a shape.
  mock_resource "aws_lb" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:loadbalancer/app/test/1"
      arn_suffix = "app/test/1"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:targetgroup/test/1"
      arn_suffix = "targetgroup/test/1"
    }
  }
  mock_resource "aws_sns_topic" {
    defaults = {
      arn = "arn:aws:sns:eu-central-1:000000000000:test-alarms"
    }
  }
  mock_resource "aws_wafv2_web_acl" {
    defaults = {
      arn = "arn:aws:wafv2:eu-central-1:000000000000:regional/webacl/test/1"
    }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = {
      arn = "arn:aws:ecs:eu-central-1:000000000000:cluster/test"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::test-access-logs"
      id  = "test-access-logs"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-central-1:000000000000:log-group:test"
    }
  }
  mock_resource "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:listener/app/test/1/1"
    }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:eu-central-1:000000000000:certificate/devices"
      domain_validation_options = [{
        domain_name           = "devices.api.example.test"
        resource_record_name  = "_x.devices.api.example.test."
        resource_record_type  = "CNAME"
        resource_record_value = "_y.acm-validations.aws."
      }]
    }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:eu-central-1:000000000000:key/test"
    }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "000000000000"
    }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      arn = "arn:aws:rds:eu-central-1:000000000000:db:test"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/test"
    }
  }
  # The load-test ALB rule builds a /32 from the NAT address, which must parse as an IPv4 address.
  mock_resource "aws_eip" {
    defaults = {
      public_ip = "198.51.100.10"
    }
  }
  mock_resource "aws_service_discovery_service" {
    defaults = {
      arn = "arn:aws:servicediscovery:eu-central-1:000000000000:service/srv-test"
    }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = {
      arn = "arn:aws:ecs:eu-central-1:000000000000:task-definition/test:1"
    }
  }
}

mock_provider "random" {}

# Every run gets the e-mail settings production requires (#781 review); runs override what they test.
variables {
  # Production refuses to run the API after the team's proof (dns_allow_list.tf). The tests must not fail then.
  test_plan_time = "2026-12-28T08:00:00Z"
  app_public_url = "https://app.example.test"
  email_provider = "ses"
  email_from     = "OSRA <no-reply@example.test>"
  signup_allowed = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
}

override_data {
  target = data.terraform_remote_state.base
  values = {
    outputs = {
      certificate_arn                = "arn:aws:acm:eu-central-1:000000000000:certificate/test"
      domain_name                    = "api.example.test"
      hosted_zone_id                 = "ZTEST"
      execution_role_arn             = "arn:aws:iam::000000000000:role/test-execution"
      api_task_role_arn              = "arn:aws:iam::000000000000:role/osra-production-api-task"
      database_url_secret_arn        = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:db"
      jwt_secret_arn                 = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:jwt"
      vault_key_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:vault"
      demo_password_secret_arn       = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:demo"
      fcm_service_account_secret_arn = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:fcm"
      apns_key_p8_secret_arn         = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apns"
      log_group_name                 = "/ecs/test-api"
      internal_hmac_secret_arn       = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:hmac"
      execution_role_name            = "test-execution"
      api_db_password_secret_arn     = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apidb"
      redis_url_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:redisurl"
      ai_engine_repository_url       = "000000000000.dkr.ecr.eu-central-1.amazonaws.com/osra-production/ai-engine"
      ai_release_bucket              = "osra-production-ai-releases-000000000000"
    }
  }
}

override_resource {
  target = aws_db_instance.main
  values = {
    address = "db.example.internal"
    master_user_secret = [{
      secret_arn    = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:rds-master"
      kms_key_id    = ""
      secret_status = "active"
    }]
  }
}

override_resource {
  target = aws_elasticache_replication_group.main
  values = {
    primary_endpoint_address = "cache.example.internal"
  }
}

# `apply` here applies to the MOCK provider only: nothing reaches AWS. It makes computed values known.
run "staging_defaults_are_unchanged" {
  command = apply

  variables {
    api_image = "example/api:test"
  }

  assert {
    condition     = length(aws_vpc_endpoint.staging_qa_bedrock) == 0 && length(aws_ecs_service.staging_qa_analyzer) == 0 && !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "OSRA_STAGING_QA_ANALYZER_ENABLED")
    error_message = "staging QA creates no endpoint, service or API gate unless explicitly requested"
  }

  assert {
    condition     = length(aws_cloudwatch_log_metric_filter.family_plan) == 0 && length(aws_cloudwatch_metric_alarm.family_plan) == 0
    error_message = "with alarms_enabled false there are no family plan filters or alarms (#816)"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.email_volume) == 0 && length(aws_cloudwatch_log_metric_filter.sos_email) == 0 && length(aws_cloudwatch_metric_alarm.sos_email) == 0
    error_message = "with alarms_enabled false there are no e-mail alarms (#637)"
  }

  assert {
    condition     = length(aws_cloudwatch_log_metric_filter.retention) == 0 && length(aws_cloudwatch_metric_alarm.retention_failed) == 0 && length(aws_cloudwatch_metric_alarm.retention_missing) == 0
    error_message = "with alarms_enabled false there are no deletion-job filters or alarms (#1377)"
  }

  assert {
    condition     = length(aws_cloudwatch_log_metric_filter.help_request_purge) == 0 && length(aws_cloudwatch_metric_alarm.help_request_purge_failed) == 0 && length(aws_cloudwatch_metric_alarm.help_request_purge_missing) == 0
    error_message = "with alarms_enabled false there are no Ask for help clean-up filters or alarms (#2031)"
  }

  assert {
    condition     = length(aws_nat_gateway.main) == 1 && length(aws_route_table.private) == 1
    error_message = "staging must keep one NAT gateway and one private route table"
  }
  assert {
    condition     = aws_db_instance.main.multi_az == false && aws_db_instance.main.backup_retention_period == 0 && aws_db_instance.main.deletion_protection == false && aws_db_instance.main.skip_final_snapshot == true
    error_message = "staging database settings changed"
  }
  assert {
    condition     = aws_db_instance.main.allocated_storage == 20 && aws_db_instance.main.instance_class == "db.t4g.micro"
    error_message = "staging database size changed"
  }
  assert {
    condition     = aws_elasticache_replication_group.main.num_cache_clusters == 1 && aws_elasticache_replication_group.main.transit_encryption_enabled == false
    error_message = "staging cache changed"
  }
  assert {
    condition     = one(aws_lb_target_group.api.health_check).path == "/health/ready" && one(aws_lb_target_group.api.health_check).unhealthy_threshold * one(aws_lb_target_group.api.health_check).interval >= 150
    error_message = "the target group must check readiness (/health/ready), and only after longer than a normal RDS failover (1 Dec 2026 load test)"
  }
  assert {
    condition     = local.redis_url == "redis://cache.example.internal:6379"
    error_message = "staging must keep a plain redis:// URL"
  }
  assert {
    condition     = length(aws_wafv2_web_acl.api) == 0 && length(aws_sns_topic.alarms) == 0 && length(aws_cloudwatch_metric_alarm.this) == 0
    error_message = "staging must not create WAF, alarm topic or the production alarms"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.alb_latency_p95) == 0 && length(aws_cloudwatch_metric_alarm.prisma_pool_timeout) == 0 && length(aws_cloudwatch_event_rule.rds_failover) == 0
    error_message = "with alarms off, staging creates none of the load-test alarms"
  }

  assert {
    condition     = aws_appautoscaling_policy.requests[0].target_tracking_scaling_policy_configuration[0].target_value == 1000
    error_message = "staging keeps the cautious 1,000 requests per task per minute by default (ADR-0056)"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.redis_memory) == 1 && aws_cloudwatch_metric_alarm.redis_memory[0].alarm_name == "osra-staging-redis-memory-70"
    error_message = "staging's Redis memory alarm must keep its name"
  }
  # Mutant this catches: engine = "redis" or family = "redis7" back in elasticache.tf (Karim 2026-12-07: all Valkey).
  assert {
    condition     = aws_elasticache_replication_group.main.engine == "valkey" && aws_elasticache_parameter_group.cache.family == "valkey8" && aws_elasticache_parameter_group.cache.name == "osra-staging-valkey"
    error_message = "the cache must run Valkey 8 (Karim 2026-12-07)"
  }
  assert {
    condition     = one([for p in aws_elasticache_parameter_group.cache.parameter : p.value if p.name == "maxmemory-policy"]) == "noeviction"
    error_message = "the Valkey parameter group must keep maxmemory-policy = noeviction (ADR-0032)"
  }
  assert {
    condition     = aws_appautoscaling_target.ecs[0].min_capacity == 2 && aws_appautoscaling_target.ecs[0].max_capacity == 4
    error_message = "staging autoscaling changed"
  }
  assert {
    condition     = aws_lb.main.enable_deletion_protection == false
    error_message = "staging ALB must stay deletable by down.sh"
  }
  assert {
    condition     = length(random_password.db) == 1 && length(aws_ecs_task_definition.db_admin) == 0 && contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "REDIS_URL")
    error_message = "staging keeps Terraform-generated secrets and a plain REDIS_URL"
  }
  assert {
    condition     = length([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name if startswith(x.name, "APNS_")]) == 0 && !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.name], "APNS_KEY_P8")
    error_message = "with apns_enabled false the task carries no APNs setting (#695)"
  }
  assert {
    condition     = length(aws_flow_log.vpc) == 0 && length(aws_s3_bucket.access_logs) == 0 && length(aws_lb.main.access_logs) == 0
    error_message = "staging creates no audit logs"
  }
  assert {
    condition     = one([for p in aws_db_parameter_group.postgres.parameter : p.value if p.name == "rds.force_ssl"]) == "1" && aws_db_instance.main.parameter_group_name == aws_db_parameter_group.postgres.name
    error_message = "the database must require TLS through its own parameter group (#766 item 9)"
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.api_https.from_port == 443 && aws_vpc_security_group_egress_rule.api_https.to_port == 443 && aws_vpc_security_group_egress_rule.api_to_rds.from_port == 5432 && aws_vpc_security_group_egress_rule.api_to_redis.from_port == 6379
    error_message = "API tasks may leave only on 443, plus PostgreSQL and Redis inside the VPC (#766 item 6)"
  }
}

run "staging_with_waf_and_audit_logs" {
  # Karim, 2 Dec 2026: staging runs the WAF and the audit logs from the beginning, as terraform.tfvars.example sets.
  command = apply

  variables {
    api_image          = "example/api:test"
    waf_enabled        = true
    audit_logs_enabled = true
  }

  assert {
    condition     = length(aws_wafv2_web_acl.api) == 1 && length(aws_wafv2_web_acl_association.api) == 1
    error_message = "staging with waf_enabled must attach the web ACL to its load balancer"
  }
  assert {
    condition     = length(aws_flow_log.vpc) == 1 && length(aws_wafv2_web_acl_logging_configuration.api) == 1 && aws_db_instance.main.enabled_cloudwatch_logs_exports == toset(["postgresql"])
    error_message = "staging with audit_logs_enabled needs VPC flow, WAF and PostgreSQL logs, like production"
  }
  assert {
    condition     = aws_cloudwatch_log_group.waf[0].retention_in_days == 90 && aws_cloudwatch_log_group.postgresql[0].retention_in_days == 90 && one([for r in aws_s3_bucket_lifecycle_configuration.access_logs[0].rule : r.expiration[0].days]) == 90
    error_message = "staging keeps every access log exactly 90 days too (privacy policy)"
  }
  assert {
    condition     = length([for f in aws_wafv2_web_acl_logging_configuration.api[0].redacted_fields : f if length(f.query_string) == 1]) == 1 && toset(flatten([for f in aws_wafv2_web_acl_logging_configuration.api[0].redacted_fields : [for h in f.single_header : h.name]])) == toset(["authorization", "cookie", "x-familyshield-signature"])
    error_message = "staging WAF logs must redact the query string and credential headers (#782)"
  }
  assert {
    condition     = length(aws_lb.main.access_logs) == 0 || !anytrue([for l in aws_lb.main.access_logs : l.enabled])
    error_message = "ALB access logs stay off in staging too: they would store the WebSocket ticket (#782)"
  }
  assert {
    condition     = length(aws_sns_topic.alarms) == 0 && length(aws_cloudwatch_metric_alarm.this) == 0
    error_message = "turning on the WAF and logs must not turn on staging's production alarms"
  }
  assert {
    condition = (
      one([for r in aws_wafv2_web_acl.api[0].rule : one(r.rule_label).name if r.name == "pairing-code" && length(r.action[0].count) == 1]) == "pairing-code" &&
      one([for r in aws_wafv2_web_acl.api[0].rule : one(one(r.statement).byte_match_statement).search_string if r.name == "pairing-code"]) == "/v1/devices/pair/" &&
      one([for r in aws_wafv2_web_acl.api[0].rule : one(one(r.statement).byte_match_statement).positional_constraint if r.name == "pairing-code"]) == "STARTS_WITH" &&
      one([for r in aws_wafv2_web_acl.api[0].rule : length(one(one(one(r.statement).byte_match_statement).field_to_match).uri_path) if r.name == "pairing-code"]) == 1 &&
      one([for r in aws_wafv2_web_acl.api[0].rule : one(r.visibility_config).sampled_requests_enabled if r.name == "pairing-code"]) == false &&
      one([for r in aws_wafv2_web_acl.api[0].rule : toset([for t in one(one(r.statement).byte_match_statement).text_transformation : "${t.priority} ${t.type}"]) if r.name == "pairing-code"]) == toset(["0 URL_DECODE", "1 LOWERCASE"])
    )
    error_message = "every way to write a pairing address must get the mark, and the mark must refuse nothing"
  }
  assert {
    condition = (
      one(aws_wafv2_web_acl_logging_configuration.api[0].logging_filter).default_behavior == "KEEP" &&
      one(one(aws_wafv2_web_acl_logging_configuration.api[0].logging_filter).filter).behavior == "DROP" &&
      one(one(aws_wafv2_web_acl_logging_configuration.api[0].logging_filter).filter).requirement == "MEETS_ALL" &&
      flatten([for c in one(one(aws_wafv2_web_acl_logging_configuration.api[0].logging_filter).filter).condition : c.action_condition[*].action]) == ["ALLOW"] &&
      one(flatten([for c in one(one(aws_wafv2_web_acl_logging_configuration.api[0].logging_filter).filter).condition : c.label_name_condition[*].label_name])) == "awswaf:${data.aws_caller_identity.current.account_id}:webacl:${aws_wafv2_web_acl.api[0].name}:pairing-code"
    )
    error_message = "the log must leave out allowed pairing requests and nothing else"
  }
}

run "armed_qa_analyzer_plans_only_the_private_scoped_route" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256         = sha256("archive-nine")
      v9b_sha256        = sha256("archive-nine-b")
      allow_read        = true
      v9_model_sha256   = sha256("weights-nine")
      v9b_model_sha256  = sha256("weights-nine-b")
      thresholds_sha256 = sha256("thresholds")
    }
    staging_qa_analyzer = {
      armed                     = true
      own_model_task_size       = true
      allow_synthetic_pair_text = true
      allow_android_sources     = true
      engine                    = "own"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  assert {
    condition     = aws_ecs_task_definition.staging_qa_analyzer[0].cpu == "2048" && aws_ecs_task_definition.staging_qa_analyzer[0].memory == "8192"
    error_message = "an armed own-model test needs two vCPUs and eight GiB"
  }

  assert {
    condition     = aws_vpc_endpoint.staging_qa_bedrock[0].region == "eu-central-1" && aws_vpc_endpoint.staging_qa_bedrock[0].vpc_endpoint_type == "Interface" && !aws_vpc_endpoint.staging_qa_bedrock[0].private_dns_enabled && !one(aws_ecs_service.staging_qa_analyzer[0].network_configuration).assign_public_ip
    error_message = "the service stays private and the model endpoint remains in Frankfurt"
  }

  # Omitting the explicit URL or substituting the public endpoint leaves this assertion red.
  assert {
    condition = alltrue([
      one([
        for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment
        : item.value if item.name == "OSRA_STAGING_QA_BEDROCK_ENDPOINT_URL"
      ]) == "https://${aws_vpc_endpoint.staging_qa_bedrock[0].dns_entry[0].dns_name}",
      !contains([
        for item in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : item.name
      ], "OSRA_STAGING_QA_BEDROCK_ENDPOINT_URL"),
    ])
    error_message = "only the armed analyzer receives the Frankfurt endpoint's regional URL"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.staging_qa_analyzer_task[0].policy).Statement == [{
      Effect   = "Allow"
      Action   = "bedrock:InvokeModel"
      Resource = "arn:aws:bedrock:eu-central-1::foundation-model/openai.gpt-oss-20b-1:0"
      Condition = {
        StringEquals = {
          "aws:RequestedRegion" = "eu-central-1"
          "aws:SourceVpce"      = "vpce-test"
        }
      }
    }]
    error_message = "the task may invoke only GPT OSS 20B through the one Frankfurt endpoint"
  }

  # Widening the endpoint policy or swapping in the execution role breaks this assertion.
  assert {
    condition = jsondecode(aws_vpc_endpoint.staging_qa_bedrock[0].policy).Statement == [{
      Effect    = "Allow"
      Principal = "*"
      Action    = "bedrock:InvokeModel"
      Resource  = "arn:aws:bedrock:eu-central-1::foundation-model/openai.gpt-oss-20b-1:0"
      Condition = {
        ArnEquals = { "aws:PrincipalArn" = aws_iam_role.staging_qa_analyzer_task[0].arn }
      }
    }]
    error_message = "the endpoint admits only the analyzer task role to invoke the approved model"
  }

  assert {
    condition     = one([for s in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].secrets : s.valueFrom if s.name == "OSRA_STAGING_QA_SYSTEM_PROMPT"]) == var.staging_qa_analyzer.prompt_secret_arn && !contains([for s in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : s.name], "OSRA_STAGING_QA_SYSTEM_PROMPT")
    error_message = "only the analyzer receives a reference to the approved prompt"
  }

  assert {
    condition = alltrue([
      for task in [aws_ecs_task_definition.api.container_definitions, aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions] :
      anytrue([for item in jsondecode(task)[0].environment : item.name == "OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT" && item.value == "1"])
    ])
    error_message = "both armed tasks must receive the same explicit synthetic pairing switch"
  }

  assert {
    condition = (
      one([for item in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : item.value if item.name == "OSRA_STAGING_QA_ANDROID_SOURCES"]) == "1" &&
      !contains([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.name], "OSRA_STAGING_QA_ANDROID_SOURCES")
    )
    error_message = "only the armed API selects the Android app and source"
  }

  # Mutant: dropping the selector from either task leaves that task on its Bedrock default.
  assert {
    condition = alltrue([
      for task in [aws_ecs_task_definition.api.container_definitions, aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions] :
      one([for item in jsondecode(task)[0].environment : item.value if item.name == "OSRA_STAGING_QA_ENGINE"]) == "own"
    ])
    error_message = "both armed tasks must receive the same explicit own-model selector"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.staging_model_archive_read[0].policy).Statement == [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = [for tag in ["v9", "v9b"] : "${local.staging_model_bucket_arn}/own-model/${tag}.tar.gz"]
    }] && aws_iam_role_policy.staging_model_archive_read[0].role == aws_iam_role.staging_qa_analyzer_task[0].name
    error_message = "only the analyzer task role can receive the two exact object reads"
  }

  assert {
    condition     = alltrue([aws_s3_bucket_public_access_block.staging_model_archives[0].block_public_acls, aws_s3_bucket_public_access_block.staging_model_archives[0].block_public_policy, aws_s3_bucket_public_access_block.staging_model_archives[0].ignore_public_acls, aws_s3_bucket_public_access_block.staging_model_archives[0].restrict_public_buckets]) && one(one(aws_s3_bucket_server_side_encryption_configuration.staging_model_archives[0].rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "the archive bucket requires all four public-access blocks and default encryption"
  }

  assert {
    condition = jsondecode(aws_s3_bucket_policy.staging_model_archives[0].policy).Statement == [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [local.staging_model_bucket_arn, "${local.staging_model_bucket_arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
    error_message = "archive access must deny non-TLS requests"
  }

  assert {
    condition     = one([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.value if item.name == "OSRA_OWN_MODEL_PRELOAD_TAGS"]) == "v9,v9b" && jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].healthCheck.startPeriod == 300
    error_message = "the archive window must warm both routes and allow cold startup before counting health failures"
  }

  assert {
    condition = alltrue([for name, expected in {
      OSRA_STAGING_QA_OWN_MODEL_ENABLED = "1"
      OSRA_OWN_MODEL_S3_REGION          = var.region
      OSRA_OWN_MODEL_REGION             = var.region
    } : one([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.value if item.name == name]) == expected])
    error_message = "the model window must enable scoring and record the actual task and bucket regions"
  }
}

run "armed_v9b_only_reads_and_preloads_exactly_one_archive" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9b_sha256 = sha256("archive-nine-b")
      allow_read = true
    }
    staging_qa_analyzer = {
      armed                     = true
      allow_synthetic_pair_text = true
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  # Mutant: granting both archive keys or preloading the missing tag widens a single-tag window.
  assert {
    condition = (
      jsondecode(aws_iam_role_policy.staging_model_archive_read[0].policy).Statement[0].Resource == ["${local.staging_model_bucket_arn}/own-model/v9b.tar.gz"] &&
      one([for item in local.staging_model_env : item.value if item.name == "OSRA_OWN_MODEL_PRELOAD_TAGS"]) == "v9b" &&
      one([for item in local.staging_model_env : item.value if item.name == "OSRA_OWN_MODEL_V9B_ARCHIVE_SHA256"]) == sha256("archive-nine-b") &&
      !anytrue([for item in local.staging_model_env : startswith(item.name, "OSRA_OWN_MODEL_V9_")])
    )
    error_message = "A v9b-only window must expose only the pinned v9b archive and preload only that tag."
  }

  assert {
    condition = alltrue([
      for task in [aws_ecs_task_definition.api.container_definitions, aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions] :
      one([for item in jsondecode(task)[0].environment : item.value if item.name == "OSRA_STAGING_QA_ENGINE"]) == "bedrock"
    ])
    error_message = "an armed window without an engine keeps the Bedrock default on both tasks"
  }
}

run "armed_window_renders_all_four_receipt_pins" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256         = sha256("archive-nine")
      v9b_sha256        = sha256("archive-nine-b")
      allow_read        = true
      v9_model_sha256   = sha256("weights-nine")
      v9b_model_sha256  = sha256("weights-nine-b")
      thresholds_sha256 = sha256("thresholds")
    }
    staging_qa_analyzer = {
      armed                     = true
      allow_synthetic_pair_text = true
      engine                    = "own"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  # Mutant: dropping any pin makes the in-process scorer refuse every own-model call.
  assert {
    condition = (
      one([for item in local.staging_model_env : item.value if item.name == "OSRA_STAGING_QA_V9_MODEL_SHA256"]) == sha256("weights-nine") &&
      one([for item in local.staging_model_env : item.value if item.name == "OSRA_STAGING_QA_V9B_MODEL_SHA256"]) == sha256("weights-nine-b") &&
      one([for item in local.staging_model_env : item.value if item.name == "OSRA_STAGING_QA_V9_THRESHOLDS_SHA256"]) == sha256("thresholds") &&
      one([for item in local.staging_model_env : item.value if item.name == "OSRA_STAGING_QA_V9B_THRESHOLDS_SHA256"]) == sha256("thresholds")
    )
    error_message = "An armed window with pins must render all four own-model receipt pins on the analyzer."
  }

  # Mutant: dropping the pins from the analyzer container (even if the local still holds them) must fail.
  assert {
    condition = alltrue([
      for pin in [
        ["OSRA_STAGING_QA_V9_MODEL_SHA256", sha256("weights-nine")],
        ["OSRA_STAGING_QA_V9B_MODEL_SHA256", sha256("weights-nine-b")],
        ["OSRA_STAGING_QA_V9_THRESHOLDS_SHA256", sha256("thresholds")],
        ["OSRA_STAGING_QA_V9B_THRESHOLDS_SHA256", sha256("thresholds")],
      ] : one([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.value if item.name == pin[0]]) == pin[1]
    ])
    error_message = "The analyzer container environment must carry all four receipt pins."
  }

  assert {
    condition     = length([for item in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : item if startswith(item.name, "OSRA_STAGING_QA_V9")]) == 0
    error_message = "Receipt pins belong to the analyzer only, never the API task."
  }
}

run "disarmed_window_renders_no_receipt_pins" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256         = sha256("archive-nine")
      v9b_sha256        = sha256("archive-nine-b")
      allow_read        = false
      v9_model_sha256   = sha256("weights-nine")
      v9b_model_sha256  = sha256("weights-nine-b")
      thresholds_sha256 = sha256("thresholds")
    }
  }

  assert {
    condition     = length(local.staging_model_env) == 0 && !anytrue([for item in local.staging_model_env : startswith(item.name, "OSRA_STAGING_QA_V9")])
    error_message = "A disarmed window must not render receipt pins."
  }
}

run "disarmed_partial_receipt_pins_render_none" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256       = sha256("archive-nine")
      v9b_sha256      = sha256("archive-nine-b")
      allow_read      = false
      v9_model_sha256 = sha256("weights-nine")
    }
  }

  assert {
    condition     = length(local.staging_model_receipt_pins) == 0
    error_message = "A partial pin set must never reach the scorer."
  }
}

run "armed_own_window_with_partial_pins_fails_plan" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256       = sha256("archive-nine")
      v9b_sha256      = sha256("archive-nine-b")
      allow_read      = true
      v9_model_sha256 = sha256("weights-nine")
    }
    staging_qa_analyzer = {
      armed                     = true
      allow_synthetic_pair_text = true
      engine                    = "own"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  expect_failures = [aws_ecs_task_definition.staging_qa_analyzer]
}

run "armed_v11_swap_prep_renders_four_checkpoint_pins_and_config_override" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256             = sha256("archive-nine")
      v9b_sha256            = sha256("archive-nine-b")
      v11_sha256            = sha256("archive-eleven")
      v11b_sha256           = sha256("archive-eleven-b")
      allow_read            = true
      v9_model_sha256       = sha256("weights-nine")
      v9b_model_sha256      = sha256("weights-nine-b")
      v11_model_sha256      = sha256("weights-eleven")
      v11b_model_sha256     = sha256("weights-eleven-b")
      thresholds_sha256     = sha256("swap-prep-config")
      serving_config_path   = "serving-v11-swap-prep.json"
      serving_config_sha256 = sha256("swap-prep-config")
    }
    staging_qa_analyzer = {
      armed                     = true
      allow_synthetic_pair_text = true
      engine                    = "both"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  # Mutant: dropping any v11/v11b archive/receipt pin or serving config override breaks this check.
  assert {
    condition = alltrue([
      for pair in [
        ["OSRA_OWN_MODEL_SERVING_CONFIG", "serving-v11-swap-prep.json"],
        ["OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", sha256("swap-prep-config")],
        ["OSRA_OWN_MODEL_V11_S3_KEY", "own-model/v11.tar.gz"],
        ["OSRA_OWN_MODEL_V11B_S3_KEY", "own-model/v11b.tar.gz"],
        ["OSRA_OWN_MODEL_V11_ARCHIVE_SHA256", sha256("archive-eleven")],
        ["OSRA_OWN_MODEL_V11B_ARCHIVE_SHA256", sha256("archive-eleven-b")],
        ["OSRA_STAGING_QA_V11_MODEL_SHA256", sha256("weights-eleven")],
        ["OSRA_STAGING_QA_V11B_MODEL_SHA256", sha256("weights-eleven-b")],
        ["OSRA_STAGING_QA_V11_THRESHOLDS_SHA256", sha256("swap-prep-config")],
        ["OSRA_STAGING_QA_V11B_THRESHOLDS_SHA256", sha256("swap-prep-config")],
      ] : one([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.value if item.name == pair[0]]) == pair[1]
    ])
    error_message = "Armed v11/v11b swap-prep window must render all four checkpoint pins and pinned serving config on the analyzer."
  }

  assert {
    condition = toset(jsondecode(aws_iam_role_policy.staging_model_archive_read[0].policy).Statement[0].Resource) == toset([
      for tag in ["v9", "v9b", "v11", "v11b"] : "${local.staging_model_bucket_arn}/own-model/${tag}.tar.gz"
    ])
    error_message = "Analyzer IAM read policy must scope strictly to the four configured checkpoint tarballs."
  }

  assert {
    condition     = length([for item in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : item if startswith(item.name, "OSRA_OWN_MODEL_") || startswith(item.name, "OSRA_STAGING_QA_V11")]) == 0
    error_message = "Swap-prep serving config and v11 pins belong to the analyzer only, never the API task."
  }
}

run "v11b_slot_serving_r14b_reads_and_preloads_the_override_key" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256         = sha256("archive-nine")
      v9b_sha256        = sha256("archive-nine-b")
      v11_sha256        = sha256("archive-eleven")
      v11b_sha256       = sha256("archive-r14b")
      allow_read        = true
      v9_model_sha256   = sha256("weights-nine")
      v9b_model_sha256  = sha256("weights-nine-b")
      v11_model_sha256  = sha256("weights-eleven")
      v11b_model_sha256 = sha256("weights-r14b")
      thresholds_sha256 = sha256("thresholds")
      s3_keys = {
        v11b = "own-model/r14b.tar.gz"
      }
    }
    staging_qa_analyzer = {
      armed                     = true
      allow_synthetic_pair_text = true
      engine                    = "own"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  # Mutant: ignoring s3_keys leaves the v11b slot on own-model/v11b.tar.gz and breaks both checks.
  assert {
    condition = alltrue([
      for pair in [
        ["OSRA_OWN_MODEL_V11_S3_KEY", "own-model/v11.tar.gz"],
        ["OSRA_OWN_MODEL_V11B_S3_KEY", "own-model/r14b.tar.gz"],
        ["OSRA_OWN_MODEL_V11B_ARCHIVE_SHA256", sha256("archive-r14b")],
        ["OSRA_STAGING_QA_V11B_MODEL_SHA256", sha256("weights-r14b")],
        ["OSRA_OWN_MODEL_PRELOAD_TAGS", "v11,v11b,v9,v9b"],
      ] : one([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.value if item.name == pair[0]]) == pair[1]
    ])
    error_message = "A slot with an s3_keys override must load its archive from the override key."
  }

  assert {
    condition = toset(jsondecode(aws_iam_role_policy.staging_model_archive_read[0].policy).Statement[0].Resource) == toset([
      for key in ["v9", "v9b", "v11", "r14b"] : "${local.staging_model_bucket_arn}/own-model/${key}.tar.gz"
    ])
    error_message = "The analyzer read policy must follow the s3_keys override and drop the unused default key."
  }
}

run "an_extra_read_key_changes_only_the_read_policy" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256         = sha256("archive-nine")
      v9b_sha256        = sha256("archive-nine-b")
      v11_sha256        = sha256("archive-eleven")
      v11b_sha256       = sha256("archive-r14b")
      allow_read        = true
      v9_model_sha256   = sha256("weights-nine")
      v9b_model_sha256  = sha256("weights-nine-b")
      v11_model_sha256  = sha256("weights-eleven")
      v11b_model_sha256 = sha256("weights-r14b")
      thresholds_sha256 = sha256("thresholds")
      s3_keys = {
        v11b = "own-model/r14b.tar.gz"
      }
      extra_read_keys = ["own-model/r19frs2.tar.gz"]
    }
    staging_qa_analyzer = {
      armed                     = true
      allow_synthetic_pair_text = true
      engine                    = "own"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  # Mutant: an extra file that takes a slot, or is preloaded, changes the container.
  assert {
    condition = alltrue([
      for pair in [
        ["OSRA_OWN_MODEL_V11B_S3_KEY", "own-model/r14b.tar.gz"],
        ["OSRA_OWN_MODEL_PRELOAD_TAGS", "v11,v11b,v9,v9b"],
      ] : one([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.value if item.name == pair[0]]) == pair[1]
    ]) && !strcontains(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions, "r19frs2")
    error_message = "An extra read key must not reach the container."
  }

  # Mutant: replacing a slot's file, a wildcard, or a second action.
  assert {
    condition = (
      length(jsondecode(aws_iam_role_policy.staging_model_archive_read[0].policy).Statement) == 1 &&
      jsondecode(aws_iam_role_policy.staging_model_archive_read[0].policy).Statement[0].Action == ["s3:GetObject"] &&
      jsondecode(aws_iam_role_policy.staging_model_archive_read[0].policy).Statement[0].Resource == [
        for key in ["v11", "r14b", "v9", "v9b", "r19frs2"] : "${local.staging_model_bucket_arn}/own-model/${key}.tar.gz"
      ]
    )
    error_message = "An extra read key must be added behind the slots' files, as one full name."
  }
}

run "an_extra_read_key_with_a_wildcard_fails_plan" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9b_sha256      = sha256("archive-nine-b")
      extra_read_keys = ["own-model/*"]
    }
  }

  expect_failures = [var.staging_qa_model_archives]
}

run "an_extra_read_key_outside_own_model_fails_plan" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9b_sha256      = sha256("archive-nine-b")
      extra_read_keys = ["eval/r19fr/s2/model.tar.gz"]
    }
  }

  expect_failures = [var.staging_qa_model_archives]
}

run "an_extra_read_key_named_twice_fails_plan" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9b_sha256      = sha256("archive-nine-b")
      extra_read_keys = ["own-model/r19frs2.tar.gz", "own-model/r19frs2.tar.gz"]
    }
  }

  expect_failures = [var.staging_qa_model_archives]
}

run "s3_keys_override_for_an_unpinned_slot_fails_plan" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9b_sha256 = sha256("archive-nine-b")
      s3_keys = {
        v11b = "own-model/r14b.tar.gz"
      }
    }
  }

  expect_failures = [var.staging_qa_model_archives]
}

run "s3_keys_override_outside_own_model_fails_plan" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9b_sha256 = sha256("archive-nine-b")
      s3_keys = {
        v9b = "other/v9b.tar.gz"
      }
    }
  }

  expect_failures = [var.staging_qa_model_archives]
}

run "v11_swap_prep_rejects_unpinned_serving_config" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256           = sha256("archive-nine")
      v9b_sha256          = sha256("archive-nine-b")
      serving_config_path = "serving-v11-swap-prep.json"
    }
  }

  expect_failures = [var.staging_qa_model_archives]
}

run "armed_v11_swap_prep_with_missing_v11_weights_pin_fails_plan" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9_sha256         = sha256("archive-nine")
      v9b_sha256        = sha256("archive-nine-b")
      v11_sha256        = sha256("archive-eleven")
      allow_read        = true
      v9_model_sha256   = sha256("weights-nine")
      v9b_model_sha256  = sha256("weights-nine-b")
      thresholds_sha256 = sha256("swap-prep-config")
    }
    staging_qa_analyzer = {
      armed                     = true
      allow_synthetic_pair_text = true
      engine                    = "own"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  override_resource {
    target          = aws_iam_role.staging_qa_analyzer_task[0]
    override_during = plan

    values = {
      arn = "arn:aws:iam::000000000000:role/test-analyzer-task"
    }
  }

  expect_failures = [aws_ecs_task_definition.staging_qa_analyzer]
}

run "disarmed_qa_analyzer_has_no_model_or_api_access" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_model_archives = {
      v9b_sha256 = sha256("archive-nine-b")
      allow_read = true
    }
    staging_qa_analyzer = {
      own_model_task_size       = true
      allow_synthetic_pair_text = true
      allow_android_sources     = true
      engine                    = "both"
      image_digest              = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr        = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn         = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn       = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn        = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  override_resource {
    target          = aws_vpc_endpoint.staging_qa_bedrock[0]
    override_during = plan

    values = {
      id = "vpce-test"
      dns_entry = [{
        dns_name       = "vpce-test.example.internal"
        hosted_zone_id = "ZTEST"
      }]
    }
  }

  assert {
    condition     = aws_ecs_task_definition.staging_qa_analyzer[0].cpu == "512" && aws_ecs_task_definition.staging_qa_analyzer[0].memory == "1024"
    error_message = "disarming restores baseline resources even when the larger size was requested"
  }

  assert {
    condition     = length(aws_ecs_service.staging_qa_analyzer) == 1 && length(aws_iam_role_policy.staging_qa_analyzer_task) == 0
    error_message = "staging can keep the analyzer provisioned without granting model access"
  }

  assert {
    condition     = one([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.value if item.name == "OSRA_STAGING_QA_ANALYZER_ENABLED"]) == "0" && length(jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].secrets) == 0
    error_message = "a disarmed analyzer has a disabled endpoint and receives no fixture secrets"
  }

  # Moving the URL outside the armed condition would give a disarmed task this setting.
  assert {
    condition     = !contains([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.name], "OSRA_STAGING_QA_BEDROCK_ENDPOINT_URL")
    error_message = "a disarmed analyzer receives no Bedrock endpoint URL"
  }

  assert {
    condition = alltrue([
      for task in [aws_ecs_task_definition.api.container_definitions, aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions] :
      !contains([for item in jsondecode(task)[0].environment : item.name], "OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT")
    ])
    error_message = "neither task may accept synthetic pairing text while disarmed"
  }

  assert {
    condition = !anytrue([
      for item in concat(
        jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment,
        jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets
      ) : startswith(item.name, "OSRA_STAGING_QA_") || item.name == "OSRA_DEPLOYMENT_SCOPE"
    ])
    error_message = "a disarmed analyzer adds no QA environment variables or secrets to the API"
  }

  assert {
    condition     = length(aws_s3_bucket.staging_model_archives) == 1 && length(aws_iam_role_policy.staging_model_archive_read) == 0 && length(local.staging_model_env) == 0
    error_message = "disarm must remove archive reads and retain the bucket"
  }

  assert {
    condition     = !contains([for item in jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].environment : item.name], "OSRA_OWN_MODEL_PRELOAD_TAGS") && jsondecode(aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions)[0].healthCheck.startPeriod == 15
    error_message = "disarm must remove model preloading and restore the ordinary health start period"
  }

  assert {
    condition = !anytrue([
      for task in [aws_ecs_task_definition.api.container_definitions, aws_ecs_task_definition.staging_qa_analyzer[0].container_definitions] :
      contains([for item in jsondecode(task)[0].environment : item.name], "OSRA_STAGING_QA_ENGINE")
    ])
    error_message = "a disarmed window renders no engine selector on either task"
  }
}

run "qa_engine_must_be_an_approved_provider" {
  command = plan

  variables {
    api_image           = "example/api:test"
    allowed_account_ids = [format("%012d", 0)]
    staging_qa_analyzer = {
      engine              = "unapproved"
      image_digest        = "sha256:${sha256("qa-image")}"
      frankfurt_vpc_cidr  = format("%d.%d.%d.%d/%d", 10, 40, 0, 0, 24)
      prompt_secret_arn   = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-prompt", 0)
      approval_secret_arn = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-approval", 0)
      pairing_secret_arn  = format("arn:aws:secretsmanager:eu-north-1:%012d:secret:test-pairing", 0)
    }
  }

  expect_failures = [var.staging_qa_analyzer]
}

run "production_settings" {
  command = apply

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  assert {
    condition = (
      length(aws_ecs_service.ai_engine) == 0 && length(aws_vpc_endpoint.ai_engine) == 0 && length(aws_subnet.ai_engine) == 0 &&
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "AI_ENGINE_URL")
    )
    error_message = "without ai_engine, no AI service and no address for one"
  }
  assert {
    condition = (
      aws_ecs_task_definition.api.task_role_arn == "arn:aws:iam::000000000000:role/osra-production-api-task" &&
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "AWS_REGION"]) == "eu-central-1" &&
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "EMAIL_PROVIDER"]) == "ses" &&
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "SIGNUP_ALLOWED_SHA256"]) == var.signup_allowed
    )
    error_message = "production must send e-mail through SES in Frankfurt with base's send-only task role"
  }
  assert {
    condition     = length(aws_nat_gateway.main) == 2 && aws_route_table_association.private[1].route_table_id == aws_route_table.private[1].id
    error_message = "production needs one NAT gateway and route table per AZ"
  }
  assert {
    condition     = aws_db_instance.main.multi_az && aws_db_instance.main.backup_retention_period == 14 && aws_db_instance.main.deletion_protection && !aws_db_instance.main.skip_final_snapshot
    error_message = "production database must be Multi-AZ, backed up 14 days, protected, with a final snapshot"
  }
  assert {
    condition     = aws_db_instance.main.final_snapshot_identifier == "osra-production-postgres-final" && aws_db_instance.main.storage_encrypted
    error_message = "production final snapshot name or encryption wrong"
  }
  assert {
    condition     = aws_db_instance.main.apply_immediately == false
    error_message = "production database changes must wait for the maintenance window"
  }
  assert {
    condition     = aws_elasticache_replication_group.main.num_cache_clusters == 2 && aws_elasticache_replication_group.main.automatic_failover_enabled && aws_elasticache_replication_group.main.transit_encryption_enabled
    error_message = "production cache must have a replica, failover and TLS"
  }
  assert {
    condition     = local.redis_url == "rediss://cache.example.internal:6379"
    error_message = "production must hand the API a rediss:// URL"
  }
  assert {
    condition     = aws_elasticache_replication_group.main.engine == "valkey" && aws_elasticache_parameter_group.cache.name == "osra-production-valkey"
    error_message = "production's cache must run Valkey 8 on its own parameter group"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.redis_memory) == 2 && length(aws_cloudwatch_metric_alarm.this) == 10
    error_message = "production needs a memory alarm per cache node, the eight service alarms and the two e-mail reputation alarms"
  }
  # Either node can be the primary, and one that is out of credits slows every request (drill of 29 Dec 2026, #1501).
  assert {
    condition = (length(aws_cloudwatch_metric_alarm.redis_cpu_credits) == 2
      && alltrue([for a in aws_cloudwatch_metric_alarm.redis_cpu_credits : a.metric_name == "CPUCreditBalance" && a.comparison_operator == "LessThanThreshold" && length(a.alarm_actions) == 1])
      && alltrue([for a in aws_cloudwatch_metric_alarm.redis_cpu_credits : a.statistic == "Minimum" && a.threshold == 30 && a.period == 300 && a.evaluation_periods == 3])
    && length(distinct([for a in aws_cloudwatch_metric_alarm.redis_cpu_credits : a.dimensions.CacheClusterId])) == 2)
    error_message = "production needs an alarm per burstable cache node when its lowest CPU credit balance stays under 30 for three five-minute readings, sent to the alarm topic"
  }
  assert {
    condition     = length(aws_wafv2_web_acl_association.api) == 1 && length(aws_sns_topic_subscription.alarms_email) == 1
    error_message = "production needs the WAF on the ALB and the alarm e-mail subscription"
  }
  assert {
    condition     = aws_appautoscaling_target.ecs[0].min_capacity == 2 && aws_appautoscaling_target.ecs[0].max_capacity == 6
    error_message = "production autoscaling must be 2-6"
  }
  assert {
    condition     = aws_lb_listener.https[0].ssl_policy == "ELBSecurityPolicy-TLS13-1-2-2021-06" && aws_lb_listener.http.default_action[0].type == "redirect"
    error_message = "production must keep TLS 1.2+/1.3 and the HTTP->HTTPS redirect"
  }
  assert {
    condition     = aws_lb.main.enable_deletion_protection
    error_message = "production ALB must be protected"
  }
  assert {
    condition     = contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.name], "INTERNAL_HMAC_SECRET") && !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "INTERNAL_HMAC_SECRET")
    error_message = "INTERNAL_HMAC_SECRET must reach the task as a secrets entry, never an environment variable"
  }
  assert {
    condition     = !strcontains(aws_ecs_task_definition.api.container_definitions, "IDLE_BUDGET_COUNTING")
    error_message = "production must not carry the staging-only idle-budget counter (#346)"
  }
  assert {
    condition     = !strcontains(aws_ecs_task_definition.api.container_definitions, "SOCIAL_MESSAGE_CONTEXT_ENABLED") && !strcontains(aws_ecs_task_definition.api.container_definitions, "CONSENT_AI_IMPROVEMENT_VISIBLE")
    error_message = "production must not carry the staging-only message-context or AI-improvement switches (#1479, #1472)"
  }
  assert {
    condition     = !strcontains(aws_ecs_task_definition.api.container_definitions, "SEED_DEMO_PASSWORD")
    error_message = "production tasks must not receive the demo password"
  }
  assert {
    condition     = one([for p in aws_db_parameter_group.postgres.parameter : p.value if p.name == "rds.force_ssl"]) == "1" && aws_db_instance.main.parameter_group_name == aws_db_parameter_group.postgres.name
    error_message = "the database must require TLS through its own parameter group (#766 item 9)"
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.api_https.from_port == 443 && aws_vpc_security_group_egress_rule.api_https.to_port == 443 && aws_vpc_security_group_egress_rule.api_to_rds.from_port == 5432 && aws_vpc_security_group_egress_rule.api_to_redis.from_port == 6379
    error_message = "API tasks may leave only on 443, plus PostgreSQL and Redis inside the VPC (#766 item 6)"
  }
  assert {
    condition     = length(random_password.db) == 0 && length(aws_secretsmanager_secret_version.database_url) == 0 && aws_db_instance.main.manage_master_user_password
    error_message = "production keeps no database password in state: RDS manages the master, production-secrets.sh writes the API's (#766 items 1, 3)"
  }
  assert {
    condition     = !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "REDIS_URL") && contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.name], "REDIS_URL")
    error_message = "production's REDIS_URL carries the AUTH token, so it must be a secrets entry"
  }
  assert {
    condition     = contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : "${x.name}=${x.value}"], "DATABASE_TLS_VERIFY=required")
    error_message = "production must set DATABASE_TLS_VERIFY=required (#777)"
  }
  assert {
    condition     = length(aws_ecs_task_definition.db_admin) == 1 && strcontains(local.db_admin_script, "sslaccept=strict&sslcert=/app/certs/rds-eu-central-1-rsa2048-g1.pem") && !strcontains(local.db_admin_script, "rds-global-bundle.pem") && !strcontains(local.db_admin_script, "verify-full")
    error_message = "the db-admin task must exist and connect with Prisma's verifying TLS form against the single eu-central-1 RDS root (#919)"
  }
  assert {
    condition     = one([for x in jsondecode(aws_ecs_task_definition.db_admin[0].container_definitions)[0].environment : x.value if x.name == "CHECKPOINT_DISABLE"]) == "1"
    error_message = "the db-admin task must not look up Prisma's update server"
  }
  assert {
    condition     = strcontains(local.db_admin_script, "&options=-c%20lock_timeout%3D5s\"\nnode_modules/.bin/prisma migrate deploy")
    error_message = "a migration must give up on a held table after 5 seconds"
  }
  assert {
    condition     = [for x in jsondecode(aws_ecs_task_definition.db_admin[0].container_definitions)[0].secrets : x.valueFrom][0] == "arn:aws:secretsmanager:eu-central-1:000000000000:secret:rds-master:password::"
    error_message = "the db-admin task must read the master password from the RDS-managed secret"
  }
  assert {
    condition     = length(aws_flow_log.vpc) == 1 && length(aws_wafv2_web_acl_logging_configuration.api) == 1 && aws_db_instance.main.enabled_cloudwatch_logs_exports == toset(["postgresql"])
    error_message = "production needs VPC flow, WAF and PostgreSQL logs (#766 item 2)"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.alb_latency_p95[0].extended_statistic == "p95" && aws_cloudwatch_metric_alarm.alb_latency_p95[0].threshold == 2 && length(aws_cloudwatch_metric_alarm.alb_traffic_drop) == 1
    error_message = "production must alarm on p95 answer time above 2 s and on a traffic drop (1 Dec 2026 load test: a failover showed no 5xx)"
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.prisma_pool_timeout[0].pattern == "\"Timed out fetching a new connection from the connection pool\"" && aws_cloudwatch_metric_alarm.prisma_pool_timeout[0].threshold == 10
    error_message = "production must count Prisma pool timeouts from the API log and alarm above 10 a minute"
  }
  assert {
    condition     = strcontains(aws_cloudwatch_event_rule.rds_failover[0].event_pattern, "failover") && aws_cloudwatch_event_target.rds_failover[0].arn == aws_sns_topic.alarms[0].arn
    error_message = "an RDS failover must reach the alarm topic"
  }
  assert {
    condition     = length(aws_lb.main.access_logs) == 0 || !anytrue([for l in aws_lb.main.access_logs : l.enabled])
    error_message = "ALB access logs must stay off: they would store the WebSocket ticket from the query string (#782)"
  }
  assert {
    condition     = length([for f in aws_wafv2_web_acl_logging_configuration.api[0].redacted_fields : f if length(f.query_string) == 1]) == 1 && toset(flatten([for f in aws_wafv2_web_acl_logging_configuration.api[0].redacted_fields : [for h in f.single_header : h.name]])) == toset(["authorization", "cookie", "x-familyshield-signature"])
    error_message = "WAF logs must redact the query string, authorization, cookie and x-familyshield-signature (#782)"
  }
  assert {
    condition     = strcontains(aws_kms_key.alarms[0].policy, "aws:SourceAccount")
    error_message = "the alarm key's service statement must be limited to this account (#782)"
  }
  assert {
    condition     = aws_cloudwatch_log_group.waf[0].retention_in_days == 90 && aws_cloudwatch_log_group.postgresql[0].retention_in_days == 90 && one([for r in aws_s3_bucket_lifecycle_configuration.access_logs[0].rule : r.expiration[0].days]) == 90
    error_message = "every production access log is kept exactly 90 days (privacy policy)"
  }
  assert {
    condition     = aws_sns_topic.alarms[0].kms_master_key_id == aws_kms_key.alarms[0].arn && length(aws_cloudwatch_event_target.guardduty_high) == 1
    error_message = "the alarm topic must use a key CloudWatch and EventBridge can use, and GuardDuty high findings must reach it"
  }
  assert {
    condition     = aws_db_instance.main.kms_key_id == aws_kms_key.rds[0].arn && length(aws_backup_selection.rds) == 1
    error_message = "production's database must use its own key and be in the daily backup plan (#766 item 5)"
  }
  assert {
    condition     = one([for r in aws_backup_plan.main[0].rule : one([for c in r.copy_action : c.lifecycle[0].delete_after])]) == 14 && one([for r in aws_backup_plan.main[0].rule : r.lifecycle[0].delete_after]) == 14
    error_message = "backups and their off-site copies are deleted after 14 days (privacy notice, #892 section 6)"
  }
  assert {
    condition     = length(aws_cloudwatch_event_target.rds_key_danger) == 1 && strcontains(aws_cloudwatch_event_rule.rds_key_danger[0].event_pattern, "ScheduleKeyDeletion")
    error_message = "a deletion or disable of the database key must alarm (#783 review)"
  }
  assert {
    condition     = length(aws_sns_topic_subscription.alarms_email_secondary) == 1
    error_message = "production alarms must reach a second address (#766 item 6)"
  }
  assert {
    condition     = length(random_password.db) == 0
    error_message = "a production plan must create no random value in env: every secret is generated out of band (#781 review B2)"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.db_admin[0].container_definitions)[0] != null && aws_ecs_task_definition.db_admin[0].execution_role_arn == aws_iam_role.db_admin_execution[0].arn && aws_ecs_task_definition.db_admin[0].execution_role_arn != aws_ecs_task_definition.api.execution_role_arn && aws_iam_role_policy.db_admin_secrets[0].role == aws_iam_role.db_admin_execution[0].id
    error_message = "the db-admin task must have its own execution role, separate from the API's (#781 review)"
  }
  assert {
    condition     = strcontains(local.db_admin_script, "PASSWORD '$verifier'") && !strcontains(local.db_admin_script, "PASSWORD '$API_DB_PASSWORD'")
    error_message = "osra_api's password must reach PostgreSQL only as a SCRAM verifier (#781 review B3)"
  }
  assert {
    condition     = length(aws_cloudwatch_log_metric_filter.family_plan) == 6 && length(aws_cloudwatch_metric_alarm.family_plan) == 6 && aws_cloudwatch_log_metric_filter.family_plan["service-pause-stopped"].pattern == "{ $.event = \"service_pause.stopped\" }" && aws_cloudwatch_log_metric_filter.family_plan["refund-unanswered"].pattern == "{ $.event = \"billing.refund_unanswered\" }" && aws_cloudwatch_metric_alarm.family_plan["refund-unanswered"].period == 7200 && aws_cloudwatch_log_metric_filter.family_plan["family-plan-recovery-ceiling"].pattern == "{ $.event = \"family_plan_recovery_ceiling\" }" && aws_cloudwatch_log_metric_filter.family_plan["family-plan-missing-expiry"].pattern == "{ $.event = \"family_plan_missing_expiry\" }"
    error_message = "production must alarm on both family plan entitlement warnings and on refunds without an answer (#811, #816)"
  }
  assert {
    condition     = alltrue([for a in aws_cloudwatch_metric_alarm.family_plan : length(a.alarm_actions) == 1 && length(coalesce(a.ok_actions, [])) == 0])
    error_message = "family plan alarms mail on ALARM only, not on every return to OK (#816 R3)"
  }
  # SES counts the e-mails itself. The day number stays below the 200 a day of an SES sandbox, or it could never ring there.
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.email_volume) == 2 && alltrue([for a in aws_cloudwatch_metric_alarm.email_volume : a.namespace == "AWS/SES" && a.metric_name == "Send" && a.statistic == "Sum" && length(coalesce(a.dimensions, {})) == 0 && length(a.alarm_actions) == 1]) && aws_cloudwatch_metric_alarm.email_volume["day"].threshold < 200 && aws_cloudwatch_metric_alarm.email_volume["day"].period == 86400 && aws_cloudwatch_metric_alarm.email_volume["hour"].period == 3600
    error_message = "production must ring when unusually many e-mails leave (#637)"
  }
  # The texts must match the lines of services/api/src/lib/sosDelivery.ts, which sos-delivery.test.ts pins.
  assert {
    condition     = aws_cloudwatch_log_metric_filter.sos_email["sos-email-refused"].pattern == "\"[sos] out-of-band outcome\" -\"emailFailed=0\"" && aws_cloudwatch_log_metric_filter.sos_email["sos-email-not-set-up"].pattern == "\"[sos] out-of-band outcome\" -\"emailUnconfigured=0\"" && aws_cloudwatch_log_metric_filter.sos_email["sos-email-dispatch-failed"].pattern == "\"[sos] out-of-band dispatch failed\"" && alltrue([for a in aws_cloudwatch_metric_alarm.sos_email : a.threshold == 0 && a.period == 60 && length(a.alarm_actions) == 1])
    error_message = "production must ring on the first SOS e-mail that was refused or not sent (#2027)"
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.retention["retention-run-failed"].pattern == "{ $.event = \"retention_run_failed\" }" && aws_cloudwatch_log_metric_filter.retention["retention-run-completed"].pattern == "{ $.event = \"retention_run_completed\" }"
    error_message = "production must count failed and completed deletion runs (#1377)"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.retention_failed[0].alarm_actions) == 1 && length(aws_cloudwatch_metric_alarm.retention_missing[0].alarm_actions) == 1 && aws_cloudwatch_metric_alarm.retention_missing[0].treat_missing_data == "breaching" && aws_cloudwatch_metric_alarm.retention_missing[0].comparison_operator == "LessThanThreshold"
    error_message = "a failed deletion run, and a day without a completed one, must both mail the alarm topic (#1377)"
  }

  assert {
    condition     = aws_cloudwatch_log_metric_filter.help_request_purge["help-request-purge-failed"].pattern == "{ $.event = \"help_request_purge_failed\" }" && aws_cloudwatch_log_metric_filter.help_request_purge["help-request-purge-completed"].pattern == "{ $.event = \"help_request_purge_completed\" }"
    error_message = "production must count failed and completed clean-ups of Ask for help messages (#2031)"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.help_request_purge_failed[0].alarm_actions) == 1 && aws_cloudwatch_metric_alarm.help_request_purge_failed[0].threshold == 0 && length(aws_cloudwatch_metric_alarm.help_request_purge_missing[0].alarm_actions) == 1 && aws_cloudwatch_metric_alarm.help_request_purge_missing[0].treat_missing_data == "breaching" && aws_cloudwatch_metric_alarm.help_request_purge_missing[0].period == 3600 && aws_cloudwatch_metric_alarm.help_request_purge_missing[0].evaluation_periods == 1
    error_message = "one failed clean-up, and an hour without a completed one, must both mail the alarm topic (#2031)"
  }
}

run "apns_off_by_default_and_mapped_when_enabled" {
  command = apply

  variables {
    api_image    = "example/api:test"
    apns_enabled = true
    apns_key_id  = "ABCDE12345"
    apns_team_id = "FGHIJ67890"
  }

  assert {
    condition = alltrue([
      contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.name], "APNS_KEY_P8"),
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.valueFrom if x.name == "APNS_KEY_P8"]) == "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apns",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "APNS_ENV"]) == "production",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "APNS_BUNDLE_ID"]) == "com.osratech.parent",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "APNS_DEVICE_BUNDLE_ID"]) == "com.osratech.child",
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "APNS_KEY_P8"),
    ])
    error_message = "apns_enabled maps the key as a secrets entry only, the ids and bundle ids as settings, and the production endpoint (#695)"
  }
}

# What the staging server runs since 24 Nov 2026 (#1083).
run "staging_apns_from_one_stored_value_to_the_sandbox" {
  command = apply

  variables {
    api_image        = "example/api:test"
    apns_enabled     = true
    apns_secret_json = true
    apns_env         = "sandbox"
  }

  assert {
    condition = alltrue([
      for name, key in { APNS_KEY_P8 = "p8", APNS_KEY_ID = "keyId", APNS_TEAM_ID = "teamId" } :
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.valueFrom if x.name == name]) == "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apns:${key}::" &&
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], name)
    ])
    error_message = "the key, its id and the team id come from the one stored value, each as a secrets entry and never as a setting"
  }

  assert {
    condition     = one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "APNS_ENV"]) == "sandbox"
    error_message = "the test iPhone's Xcode build registers sandbox tokens"
  }
}

run "apns_ids_from_two_places_are_refused" {
  command = plan

  variables {
    api_image        = "example/api:test"
    apns_enabled     = true
    apns_secret_json = true
    apns_key_id      = "ABCDE12345"
  }

  expect_failures = [aws_ecs_task_definition.api]
}

run "apns_env_takes_only_apples_two_names" {
  command = plan

  variables {
    api_image = "example/api:test"
    apns_env  = "prod"
  }

  expect_failures = [var.apns_env]
}

run "store_billing_off_by_default" {
  command = apply

  variables {
    api_image = "example/api:test"
  }

  assert {
    condition = (
      length(aws_iam_role.api_billing) == 0 &&
      length([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x if startswith(x.name, "PLAY_") || startswith(x.name, "APPLE_IAP_")]) == 0
    )
    error_message = "with no store settings the task has no billing role and no store setting (#685)"
  }
}

run "store_billing_mapped_when_set" {
  command = apply

  variables {
    api_image = "example/api:test"
    play_billing = {
      wif_provider               = "projects/123456789/locations/global/workloadIdentityPools/osra-test/providers/aws"
      service_account_email      = "play-billing@osra-test.iam.gserviceaccount.com"
      rtdn_audience              = "https://api.example.com/v1/billing/google/rtdn"
      rtdn_service_account_email = "play-push@osra-test.iam.gserviceaccount.com"
    }
    apple_iap = { app_id = "1234567890" }
  }

  assert {
    condition = (
      length(aws_iam_role.api_billing) == 1 &&
      length([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x if startswith(x.name, "PLAY_")]) == 5 &&
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "APPLE_IAP_ALLOW_SANDBOX"]) == "false"
    )
    error_message = "store settings map the five Play names, the Apple names with the sandbox off, and one role (#685)"
  }
}

run "production_refuses_play_on_the_api_role" {
  command = plan

  variables {
    environment              = "production"
    email_provider           = "ses"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    play_billing = {
      wif_provider               = "projects/123456789/locations/global/workloadIdentityPools/osra-production/providers/aws"
      service_account_email      = "play-billing@osra-test.iam.gserviceaccount.com"
      rtdn_audience              = "https://api.example.com/v1/billing/google/rtdn"
      rtdn_service_account_email = "play-push@osra-test.iam.gserviceaccount.com"
    }
  }

  expect_failures = [terraform_data.production_guard]
}

run "store_billing_refuses_a_personal_account" {
  command = plan

  variables {
    api_image = "example/api:test"
    play_billing = {
      wif_provider               = "projects/123456789/locations/global/workloadIdentityPools/osra-test/providers/aws"
      service_account_email      = "someone@example.com"
      rtdn_audience              = "https://api.example.com/v1/billing/google/rtdn"
      rtdn_service_account_email = "play-push@osra-test.iam.gserviceaccount.com"
    }
  }

  expect_failures = [var.play_billing]
}

run "apns_needs_both_ids" {
  command = plan

  variables {
    api_image    = "example/api:test"
    apns_enabled = true
    apns_key_id  = "ABCDE12345"
  }

  expect_failures = [aws_ecs_task_definition.api]
}

run "failover_needs_two_nodes" {
  command = plan

  variables {
    api_image       = "example/api:test"
    redis_failover  = true
    redis_num_nodes = 1
  }

  expect_failures = [var.redis_failover]
}

# The task role is there in both, so only the spelling can fail them (Codex's review of #1982).
run "production_refuses_an_uppercase_email_provider" {
  command = plan

  variables {
    environment              = "production"
    email_provider           = "SES"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

# Without a list the API lets everyone sign up, so production has to say who may.
run "production_refuses_without_a_signup_list" {
  command = plan

  variables {
    environment              = "production"
    signup_allowed           = ""
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "signup_list_takes_digests_not_addresses" {
  command = plan

  variables {
    environment              = "production"
    signup_allowed           = "someone@example.test"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [var.signup_allowed]
}

run "production_refuses_a_padded_email_provider" {
  command = plan

  variables {
    environment              = "production"
    email_provider           = " ses "
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

# B1: production without any one protection fails to plan.

run "production_email_requires_the_task_role" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  override_data {
    target = data.terraform_remote_state.base
    values = {
      outputs = {
        certificate_arn                = "arn:aws:acm:eu-central-1:000000000000:certificate/test"
        domain_name                    = "api.example.test"
        hosted_zone_id                 = "ZTEST"
        execution_role_arn             = "arn:aws:iam::000000000000:role/test-execution"
        database_url_secret_arn        = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:db"
        jwt_secret_arn                 = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:jwt"
        vault_key_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:vault"
        demo_password_secret_arn       = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:demo"
        fcm_service_account_secret_arn = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:fcm"
        apns_key_p8_secret_arn         = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apns"
        log_group_name                 = "/ecs/test-api"
        internal_hmac_secret_arn       = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:hmac"
        execution_role_name            = "test-execution"
        api_db_password_secret_arn     = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apidb"
        redis_url_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:redisurl"
      }
    }
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_db_multi_az" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = false
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_db_backup_retention_days" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 0
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

# #1377: 7 days used to pass. The published period is 14, so any other value fails the plan.
run "production_requires_exactly_14_backup_days" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 7
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_db_deletion_protection" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = false
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_db_skip_final_snapshot" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = true
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_redis_transit_encryption" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = false
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_nat_gateway_count" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 1
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_waf_enabled" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = false
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_alarms_enabled" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = false
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_alb_deletion_protection" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = false
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_region" {
  command = plan

  variables {
    environment              = "production"
    region                   = "us-east-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_assume_role_arn" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = ""
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_cors_origin" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = ""
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_alarm_email_secondary" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_secrets_out_of_band" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_audit_logs_enabled" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_requires_offsite_backup_copy" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-central-1:111111111111:backup-vault:same-region"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [terraform_data.production_guard]
}

# Closed-beta option (#892 section 6): the daily backup stays in Frankfurt, with no copy to eu-west-1.
# The guard must accept it, the in-account plan and its 14-day lifecycle stay, and no copy_action is planned.
run "production_offsite_copy_off" {
  command = apply

  variables {
    environment                 = "production"
    region                      = "eu-central-1"
    api_image                   = "example/api:test"
    api_cpu                     = 1024
    api_memory                  = 2048
    api_min_count               = 2
    api_max_count               = 6
    nat_gateway_count           = 2
    db_instance_class           = "db.t4g.small"
    db_multi_az                 = true
    db_allocated_storage        = 50
    db_max_allocated_storage    = 200
    db_backup_retention_days    = 14
    db_deletion_protection      = true
    db_skip_final_snapshot      = false
    db_performance_insights     = true
    redis_num_nodes             = 2
    redis_failover              = true
    redis_transit_encryption    = true
    alb_deletion_protection     = true
    waf_enabled                 = true
    alarms_enabled              = true
    alarm_email                 = "alerts@example.test"
    alarm_email_secondary       = "oncall@example.test"
    secrets_out_of_band         = true
    audit_logs_enabled          = true
    db_customer_kms_key         = true
    backup_copy_account_id      = "111111111111"
    backup_copy_vault_arn       = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin                 = "https://app.example.test"
    allowed_account_ids         = ["000000000000"]
    assume_role_arn             = "arn:aws:iam::000000000000:role/test-deploy"
    backup_offsite_copy_enabled = false
  }

  assert {
    condition     = length(aws_backup_plan.main) == 1 && length(aws_backup_selection.rds) == 1
    error_message = "with the off-site copy off, production still has its daily in-account backup plan"
  }
  assert {
    condition     = alltrue([for r in aws_backup_plan.main[0].rule : length(r.copy_action) == 0 && r.lifecycle[0].delete_after == 14])
    error_message = "backup_offsite_copy_enabled = false must plan no copy_action, and keep the 14-day lifecycle"
  }
  assert {
    condition     = !strcontains(aws_kms_key.rds[0].policy, "BackupCopyAccountReads")
    error_message = "with the off-site copy off, no other account may read the database key"
  }
}

run "environment_must_be_staging_or_production" {
  command = plan

  variables {
    environment = "prod"
    api_image   = "example/api:test"
  }

  expect_failures = [var.environment]
}

# --- Load-test stack (loadtest/README.md, plan of 27 Nov 2026) ---------------------------------------------------

# Staging with nothing optional on: its base makes no service credential (#637).
run "minimal_staging_says_it_has_no_service_credential" {
  command = apply

  variables {
    api_image = "example/api:test"
  }

  override_data {
    target = data.terraform_remote_state.base
    values = {
      outputs = {
        certificate_arn                = "arn:aws:acm:eu-central-1:000000000000:certificate/test"
        domain_name                    = "api.example.test"
        hosted_zone_id                 = "ZTEST"
        execution_role_arn             = "arn:aws:iam::000000000000:role/test-execution"
        api_task_role_arn              = "arn:aws:iam::000000000000:role/osra-production-api-task"
        database_url_secret_arn        = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:db"
        jwt_secret_arn                 = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:jwt"
        vault_key_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:vault"
        demo_password_secret_arn       = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:demo"
        fcm_service_account_secret_arn = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:fcm"
        apns_key_p8_secret_arn         = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apns"
        log_group_name                 = "/ecs/test-api"
        internal_hmac_secret_arn       = ""
        execution_role_name            = "test-execution"
        api_db_password_secret_arn     = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apidb"
        redis_url_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:redisurl"
        ai_engine_repository_url       = "000000000000.dkr.ecr.eu-central-1.amazonaws.com/osra-production/ai-engine"
        ai_release_bucket              = "osra-production-ai-releases-000000000000"
      }
    }
  }

  assert {
    condition = alltrue([
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "OSRA_NO_SERVICE_CREDENTIAL"]) == "1",
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.name], "INTERNAL_HMAC_SECRET"),
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "OSRA_DEPLOYMENT_SCOPE"),
    ])
    error_message = "without this setting the API would refuse to start on a plain staging stack"
  }
}

run "staging_with_a_service_credential_must_use_it" {
  command = apply

  variables {
    api_image = "example/api:test"
  }

  assert {
    condition = alltrue([
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "OSRA_NO_SERVICE_CREDENTIAL"),
      contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.name], "INTERNAL_HMAC_SECRET"),
    ])
    error_message = "a stack that has the credential gets no excuse"
  }
}

run "loadtest_mode_is_off_by_default" {
  command = apply

  variables {
    api_image = "example/api:test"
  }

  assert {
    condition = alltrue([
      length(jsondecode(aws_ecs_task_definition.api.container_definitions)) == 1,
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "OSRA_DEPLOYMENT_SCOPE"),
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "RATE_LIMIT_GLOBAL_MAX"),
      !contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name], "AI_ENGINE_URL"),
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "LOG_LEVEL"]) == "info",
      length(aws_ecs_task_definition.loadtest_k6) == 0,
      length(aws_security_group.loadtest_k6) == 0,
      length(aws_vpc_security_group_ingress_rule.alb_from_loadtest_nat) == 0,
      length(aws_ecs_task_definition.loadtest_runner) == 0,
      length(aws_iam_role.loadtest_runner) == 0,
      length(aws_ecs_task_definition.loadtest_guard) == 0,
      length(aws_iam_role.loadtest_guard) == 0,
    ])
    error_message = "staging and production get no load-test setting, sidecar, generator, runner, guard or ALB rule"
  }
}

run "loadtest_mode_wires_the_stub_the_limit_and_the_generators" {
  command = apply

  variables {
    environment    = "loadtest"
    api_image      = "example/api:test"
    loadtest_mode  = true
    allowed_cidrs  = ["203.0.113.7/32"]
    base_state_key = "loadtest/base/terraform.tfstate"
  }

  assert {
    condition = alltrue([
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "OSRA_DEPLOYMENT_SCOPE"]) == "loadtest",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "RATE_LIMIT_GLOBAL_MAX"]) == "1000000",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "AI_ENGINE_URL"]) == "http://localhost:8000",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "LOG_LEVEL"]) == "warn",
      jsondecode(aws_ecs_task_definition.api.container_definitions)[1].name == "ai-stub",
      !jsondecode(aws_ecs_task_definition.api.container_definitions)[1].essential,
      length(aws_ecs_task_definition.loadtest_k6) == 1,
      one([for x in jsondecode(aws_ecs_task_definition.loadtest_k6[0].container_definitions)[0].secrets : x.valueFrom if x.name == "JWT_SECRET"]) == "arn:aws:secretsmanager:eu-central-1:000000000000:secret:jwt",
      length(aws_vpc_security_group_ingress_rule.alb_from_loadtest_nat) == 1,
      aws_ecs_task_definition.api.family == "osra-loadtest-api",
    ])
    error_message = "loadtest_mode sets the scope, the raised limit, the stub sidecar, warn logging, the k6 task and the NAT-only ALB rule"
  }
}

run "loadtest_runner_and_deadline_guard" {
  command = apply

  variables {
    environment           = "loadtest"
    api_image             = "example/api:test"
    loadtest_mode         = true
    allowed_cidrs         = ["203.0.113.7/32"]
    base_state_key        = "loadtest/base/terraform.tfstate"
    loadtest_deadline_utc = "2026-12-01T05:00:00"
    loadtest_k6_cpu       = 2048
  }

  assert {
    condition = alltrue([
      length(aws_ecs_task_definition.loadtest_runner) == 1,
      aws_ecs_task_definition.loadtest_runner[0].task_role_arn == aws_iam_role.loadtest_runner[0].arn,
      one([for x in jsondecode(aws_ecs_task_definition.loadtest_runner[0].container_definitions)[0].environment : x.value if x.name == "DEADLINE_UTC"]) == "2026-12-01T05:00:00",
      length(aws_ecs_task_definition.loadtest_guard) == 1,
      aws_ecs_task_definition.loadtest_guard[0].task_role_arn == aws_iam_role.loadtest_guard[0].arn,
      one([for x in jsondecode(aws_ecs_task_definition.loadtest_guard[0].container_definitions)[0].environment : x.value if x.name == "DEADLINE_UTC"]) == "2026-12-01T05:00:00",
      aws_ecs_task_definition.loadtest_k6[0].cpu == "2048",
      aws_iam_role.loadtest_runner[0].name == "osra-loadtest-runner",
      aws_iam_role.loadtest_guard[0].name == "osra-loadtest-guard",
      # Both roles trust ECS tasks only: the guard policy lets osra-loadtest-* roles be passed to nothing else.
      jsondecode(aws_iam_role.loadtest_runner[0].assume_role_policy).Statement[0].Principal.Service == "ecs-tasks.amazonaws.com",
      jsondecode(aws_iam_role.loadtest_guard[0].assume_role_policy).Statement[0].Principal.Service == "ecs-tasks.amazonaws.com",
    ])
    error_message = "the runner and the deadline guard are ECS tasks with their own ECS-only roles, armed for the given UTC time"
  }

  # The failover drill (#1501): the runner asks the API through this stack's load balancer, and may force a failover
  # of this stack's database and of no other. Mutant: Resource = "*" on the FailoverDrill statement.
  assert {
    condition = alltrue([
      one([for x in jsondecode(aws_ecs_task_definition.loadtest_runner[0].container_definitions)[0].environment : x.value if x.name == "API_URL"]) == "http://${aws_lb.main.dns_name}",
      one([for s in jsondecode(aws_iam_role_policy.loadtest_runner[0].policy).Statement : s.Resource if contains(flatten([s.Action]), "rds:RebootDBInstance")]) == aws_db_instance.main.arn,
      alltrue([for s in jsondecode(aws_iam_role_policy.loadtest_runner[0].policy).Statement : length([for a in flatten([s.Action]) : a if startswith(a, "rds:") && !contains(["rds:RebootDBInstance", "rds:DescribeDBInstances"], a)]) == 0]),
    ])
    error_message = "the runner measures the drill through this stack's load balancer and can fail over only this stack's database"
  }
}

run "production_refuses_loadtest_mode" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    loadtest_mode            = true
    # the load-test base key, so the remote-state precondition passes and these two guards are the ones tested
    base_state_key = "loadtest/base/terraform.tfstate"
  }

  expect_failures = [terraform_data.production_guard, terraform_data.loadtest_guard]
}

run "staging_refuses_loadtest_mode" {
  command = plan

  variables {
    api_image      = "example/api:test"
    loadtest_mode  = true
    base_state_key = "loadtest/base/terraform.tfstate"
  }

  expect_failures = [terraform_data.loadtest_guard]
}

run "loadtest_mode_refuses_staging_base_state" {
  command = plan

  variables {
    environment   = "loadtest"
    api_image     = "example/api:test"
    loadtest_mode = true
    allowed_cidrs = ["203.0.113.7/32"]
    # base_state_key left at its default, staging/base/terraform.tfstate
  }

  expect_failures = [data.terraform_remote_state.base]
}

run "loadtest_mode_refuses_another_state_bucket" {
  command = plan

  variables {
    environment    = "loadtest"
    api_image      = "example/api:test"
    loadtest_mode  = true
    allowed_cidrs  = ["203.0.113.7/32"]
    base_state_key = "loadtest/base/terraform.tfstate"
    state_bucket   = "osra-terraform-state-000000000000-eu-central-1"
  }

  expect_failures = [data.terraform_remote_state.base]
}

run "staging_sms_wires_sender_mirror_secret_and_task_role" {
  command = apply

  variables {
    environment         = "staging"
    region              = "eu-north-1"
    api_image           = "example/api:test"
    allowed_account_ids = ["000000000000"]
    allowed_cidrs       = ["203.0.113.7/32"]
    staging_sms = {
      origination_identity    = "phone-4c6310c56c94479594eee67366a16efb"
      email_mirror_secret_arn = "arn:aws:secretsmanager:eu-north-1:000000000000:secret:osra-staging/sms-email-mirror-Z95MQV"
    }
  }

  assert {
    condition = alltrue([
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "OSRA_DEPLOYMENT_SCOPE"]) == "staging",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "SMS_PROVIDER"]) == "aws",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "SMS_ORIGINATION_IDENTITY"]) == "phone-4c6310c56c94479594eee67366a16efb",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "AWS_REGION"]) == "eu-north-1",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.valueFrom if x.name == "OSRA_STAGING_SMS_EMAIL_MIRROR"]) == "arn:aws:secretsmanager:eu-north-1:000000000000:secret:osra-staging/sms-email-mirror-Z95MQV",
      length(aws_iam_role.staging_api_task) == 1,
      aws_ecs_task_definition.api.task_role_arn == aws_iam_role.staging_api_task[0].arn,
      strcontains(aws_iam_role_policy.staging_api_sms_and_ses[0].policy, "sms-voice:SendTextMessage"),
      strcontains(aws_iam_role_policy.staging_sms_api_execution[0].policy, "osra-staging/sms-email-mirror-Z95MQV"),
      length(aws_iam_role_policy.staging_api_whatsapp) == 0,
      alltrue([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name != "OTP_CHANNEL"]),
    ])
    error_message = "staging_sms must wire SMS_PROVIDER=aws, SMS_ORIGINATION_IDENTITY, OSRA_STAGING_SMS_EMAIL_MIRROR secret, and task-role sms-voice:SendTextMessage in staging"
  }
}

run "staging_whatsapp_grants_only_the_linked_sender_and_preserves_sms" {
  command = apply

  variables {
    environment         = "staging"
    region              = "eu-north-1"
    api_image           = "example/api:test"
    allowed_account_ids = ["000000000000"]
    allowed_cidrs       = ["203.0.113.7/32"]
    staging_sms = {
      sms_region              = "eu-north-1"
      email_mirror_secret_arn = "arn:aws:secretsmanager:eu-north-1:000000000000:secret:osra-staging/sms-email-mirror-Z95MQV"
    }
    staging_whatsapp = {
      phone_number_id    = "phone-number-id-0123456789abcdef0123456789abcdef"
      template_name      = "osra_other_verification_code"
      template_language  = "ar"
      template_languages = ["fr", "ar"]
    }
  }

  # Mutants include a wildcard or second action, keeping the API ID prefix in the resource ARN,
  # using a different sender in the environment, or setting SMS to the WhatsApp region.
  assert {
    condition = (
      jsonencode(jsondecode(aws_iam_role_policy.staging_api_whatsapp[0].policy).Statement) == jsonencode([{
        Effect   = "Allow"
        Action   = "social-messaging:SendWhatsAppMessage"
        Resource = "arn:aws:social-messaging:eu-central-1:000000000000:phone-number-id/0123456789abcdef0123456789abcdef"
        Condition = {
          StringEquals = { "aws:RequestedRegion" = "eu-central-1" }
        }
      }]) &&
      aws_iam_role_policy.staging_api_whatsapp[0].role == aws_iam_role.staging_api_task[0].id &&
      aws_ecs_task_definition.api.task_role_arn == aws_iam_role.staging_api_task[0].arn
    )
    error_message = "The staging API role must send WhatsApp messages from exactly the linked Frankfurt sender."
  }

  assert {
    condition = alltrue([
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "OTP_CHANNEL"]) == "whatsapp",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "WHATSAPP_PROVIDER"]) == "aws",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "AWS_WHATSAPP_REGION"]) == "eu-central-1",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "WHATSAPP_ORIGINATION_PHONE_NUMBER_ID"]) == var.staging_whatsapp.phone_number_id,
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "WHATSAPP_TEMPLATE_NAME"]) == "osra_other_verification_code",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "WHATSAPP_TEMPLATE_LANG"]) == "ar",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "WHATSAPP_TEMPLATE_LANGS"]) == "ar,fr",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "WHATSAPP_META_API_VERSION"]) == "v25.0",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "SMS_PROVIDER"]) == "aws",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "AWS_SMS_REGION"]) == "eu-north-1",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.valueFrom if x.name == "OSRA_STAGING_SMS_EMAIL_MIRROR"]) == var.staging_sms.email_mirror_secret_arn,
    ])
    error_message = "Live WhatsApp must use its configured phone and template while the existing SMS provider, region and mirror stay in place."
  }
}

run "staging_whatsapp_defaults_to_the_fallback_template" {
  command = apply

  variables {
    environment         = "staging"
    region              = "eu-north-1"
    api_image           = "example/api:test"
    allowed_account_ids = ["000000000000"]
    allowed_cidrs       = ["203.0.113.7/32"]
    staging_whatsapp = {
      phone_number_id = "phone-number-id-0123456789abcdef0123456789abcdef"
    }
  }

  # A default list of all locales would try templates Meta may not have approved yet.
  assert {
    condition = alltrue([
      aws_ecs_task_definition.api.task_role_arn == aws_iam_role.staging_api_task[0].arn,
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "WHATSAPP_TEMPLATE_LANG"]) == "en",
      alltrue([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name != "WHATSAPP_TEMPLATE_LANGS"]),
    ])
    error_message = "Without approved locales, the staging sender must use its English fallback and still have a sending role."
  }
}

run "staging_whatsapp_refuses_a_wildcard_sender" {
  command = plan

  variables {
    environment         = "staging"
    region              = "eu-north-1"
    api_image           = "example/api:test"
    allowed_account_ids = ["000000000000"]
    allowed_cidrs       = ["203.0.113.7/32"]
    staging_whatsapp = {
      phone_number_id = "phone-number-id-*"
    }
  }

  expect_failures = [var.staging_whatsapp]
}

run "production_refuses_staging_messaging" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    base_state_key           = "production/base/terraform.tfstate"
    staging_sms = {
      origination_identity    = "phone-4c6310c56c94479594eee67366a16efb"
      email_mirror_secret_arn = "arn:aws:secretsmanager:eu-north-1:000000000000:secret:osra-staging/sms-email-mirror-Z95MQV"
    }
    staging_whatsapp = {
      phone_number_id = "phone-number-id-0123456789abcdef0123456789abcdef"
    }
  }

  expect_failures = [var.staging_sms, var.staging_whatsapp]
}

# #1398: routine device check-ins on their own hostname, on an ALB without WAF that forwards nothing else.
run "device_hostname_off_by_default" {
  command = apply

  variables {
    api_image = "example/api:test"
  }

  assert {
    condition     = length(aws_lb.devices) == 0 && length(aws_lb_listener_rule.devices) == 0 && output.device_api_url == ""
    error_message = "the device hostname must not exist unless device_hostname_enabled is set"
  }
}

run "device_hostname_serves_only_device_routes_without_waf" {
  command = apply

  # The mock gives every target group the same ARN, which would collapse the service's two
  # load_balancer blocks into one set element.
  override_resource {
    target = aws_lb_target_group.devices
    values = {
      arn        = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:targetgroup/test-dev/2"
      arn_suffix = "targetgroup/test-dev/2"
    }
  }

  variables {
    api_image               = "example/api:test"
    device_hostname_enabled = true
    waf_enabled             = true
  }

  assert {
    condition     = length(aws_lb.devices) == 1 && output.device_api_url == "https://devices.api.example.test"
    error_message = "device hostname ALB and URL missing"
  }
  assert {
    condition     = aws_lb_listener.devices_https[0].default_action[0].type == "fixed-response" && aws_lb_listener.devices_https[0].default_action[0].fixed_response[0].status_code == "404"
    error_message = "anything not listed must answer 404 on the device hostname"
  }
  assert {
    condition     = alltrue([for r in aws_lb_listener_rule.devices : length(r.condition) == 2])
    error_message = "every device rule needs both a path and a method condition"
  }
  assert {
    condition     = alltrue([for g in local.device_route_groups : length(g.paths) + length(g.methods) <= 5])
    error_message = "an ALB rule allows at most 5 condition values"
  }
  assert {
    condition     = alltrue([for g in local.device_route_groups : alltrue([for p in g.paths : length(regexall("auth|pair|controls|account|billing|/ack|history", p)) == 0])])
    error_message = "the device hostname must never forward sign-in, pairing, parent controls, account, billing or acks"
  }
  assert {
    condition     = local.device_route_groups["device-reads"].methods == ["GET"]
    error_message = "rules and blocklists are GET only on the device hostname (PUT/PATCH are parent actions)"
  }
  assert {
    condition     = length(aws_wafv2_web_acl_association.api) == 1 && aws_wafv2_web_acl_association.api[0].resource_arn == aws_lb.main.arn
    error_message = "the WAF stays on the main ALB only"
  }
  assert {
    condition     = length(aws_ecs_service.api[0].load_balancer) == 2
    error_message = "the API tasks must serve both target groups"
  }
  assert {
    condition     = length(aws_appautoscaling_policy.requests_devices) == 1
    error_message = "autoscaling must also track device-host requests"
  }
  assert {
    condition     = contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : "${x.name}=${x.value}"], "DEVICE_API_HOST=devices.api.example.test")
    error_message = "the API must advertise the device hostname"
  }
}

# #2354: a computer's waiting question. Off, nothing of it exists.
run "command_wait_off_by_default" {
  command = apply

  variables {
    api_image      = "example/api:test"
    allowed_cidrs  = ["203.0.113.7/32"]
    alarms_enabled = true
  }

  assert {
    condition     = length(aws_lb_target_group.command_wait) == 0 && length(aws_lb_listener_rule.command_wait) == 0 && length(aws_appautoscaling_policy.requests_command_wait) == 0 && length(aws_cloudwatch_metric_alarm.command_wait_full) == 0 && length(aws_ecs_service.api[0].load_balancer) == 1
    error_message = "nothing for waiting questions may exist unless api_command_wait_max_open is set"
  }
  assert {
    condition     = !strcontains(aws_ecs_task_definition.api.container_definitions, "COMMAND_WAIT_MAX_OPEN") && !contains(keys(aws_cloudwatch_metric_alarm.alb_latency_p95[0].dimensions), "TargetGroup")
    error_message = "without waiting the task and the answer-time alarm stay as they were"
  }
}

run "command_wait_is_kept_apart_from_ordinary_work" {
  command = apply

  # Different ARNs, or the service's load_balancer blocks would collapse into one.
  override_resource {
    target = aws_lb_target_group.devices
    values = {
      arn        = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:targetgroup/test-dev/2"
      arn_suffix = "targetgroup/test-dev/2"
    }
  }
  override_resource {
    target = aws_lb_target_group.command_wait["main"]
    values = {
      arn        = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:targetgroup/test-wait/3"
      arn_suffix = "targetgroup/test-wait/3"
    }
  }
  override_resource {
    target = aws_lb_target_group.command_wait["devices"]
    values = {
      arn        = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:targetgroup/test-dev-wait/4"
      arn_suffix = "targetgroup/test-dev-wait/4"
    }
  }
  override_resource {
    target = aws_lb_listener.devices_https
    values = {
      arn = "arn:aws:elasticloadbalancing:eu-central-1:000000000000:listener/app/devices/2/2"
    }
  }

  variables {
    api_image                 = "example/api:test"
    allowed_cidrs             = ["203.0.113.7/32"]
    alarms_enabled            = true
    device_hostname_enabled   = true
    api_command_wait_max_open = 500
  }

  assert {
    condition     = length(aws_ecs_service.api[0].load_balancer) == 4
    error_message = "the API tasks must serve the ordinary and the waiting group of both load balancers"
  }
  assert {
    condition     = alltrue([for g in aws_lb_target_group.command_wait : tonumber(g.deregistration_delay) > 50 && g.health_check[0].path == "/health/ready" && length(g.name) <= 32])
    error_message = "a leaving task must get longer than the longest wait (50 s)"
  }
  assert {
    condition     = aws_lb.devices[0].idle_timeout > 50
    error_message = "the device load balancer must not close a waiting question"
  }
  assert {
    condition = alltrue([for r in aws_lb_listener_rule.command_wait : r.priority < 10
      && one(flatten([for c in r.condition : [for p in c.path_pattern : p.values]])) == "/v1/devices/*/commands"
      && one(flatten([for c in r.condition : [for m in c.http_request_method : m.values]])) == "GET"
    && one(flatten([for c in r.condition : [for q in c.query_string : "${q.key}=${q.value}"]])) == "wait=1"])
    error_message = "only GET /v1/devices/*/commands?wait=1 may leave the ordinary group, before every other rule"
  }
  assert {
    condition = (aws_lb_listener_rule.command_wait["main"].listener_arn == aws_lb_listener.https[0].arn
      && aws_lb_listener_rule.command_wait["devices"].listener_arn == aws_lb_listener.devices_https[0].arn
      && aws_lb_listener_rule.command_wait["main"].action[0].target_group_arn == aws_lb_target_group.command_wait["main"].arn
    && aws_lb_listener_rule.command_wait["devices"].action[0].target_group_arn == aws_lb_target_group.command_wait["devices"].arn)
    error_message = "each load balancer forwards to its own waiting group"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.alb_latency_p95[0].dimensions["TargetGroup"] == aws_lb_target_group.api.arn_suffix && aws_cloudwatch_metric_alarm.alb_latency_p95[0].threshold == 2
    error_message = "the answer-time alarm watches ordinary work only, at the same threshold"
  }
  assert {
    condition     = endswith(aws_appautoscaling_policy.requests.0.target_tracking_scaling_policy_configuration[0].predefined_metric_specification[0].resource_label, aws_lb_target_group.api.arn_suffix) && length(aws_appautoscaling_policy.requests_command_wait) == 2
    error_message = "the number of waiting questions has scaling policies of its own"
  }
  assert {
    condition     = contains([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : "${x.name}=${x.value}"], "COMMAND_WAIT_MAX_OPEN=500")
    error_message = "the API must get the number"
  }
  assert {
    condition     = strcontains(aws_cloudwatch_log_metric_filter.command_wait_full[0].pattern, "command waits") && aws_cloudwatch_log_metric_filter.command_wait_full[0].metric_transformation[0].name == aws_cloudwatch_metric_alarm.command_wait_full[0].metric_name && aws_cloudwatch_metric_alarm.command_wait_full[0].threshold == 10
    error_message = "somebody must notice when computers find no place for a long time"
  }
}

run "command_wait_refuses_more_than_was_measured" {
  command = plan

  variables {
    api_image                 = "example/api:test"
    allowed_cidrs             = ["203.0.113.7/32"]
    api_command_wait_max_open = 2001
  }

  expect_failures = [var.api_command_wait_max_open]
}

# A deployment may start fewer extra tasks, so that the database's connections suffice (production.tfvars.example).
run "api_deployment_ceiling" {
  command = apply

  variables {
    api_image                      = "example/api:test"
    allowed_cidrs                  = ["203.0.113.7/32"]
    api_deployment_maximum_percent = 150
  }

  assert {
    condition     = aws_ecs_service.api[0].deployment_maximum_percent == 150 && aws_ecs_service.api[0].deployment_minimum_healthy_percent == 100
    error_message = "the deployment ceiling comes from api_deployment_maximum_percent, and no healthy task stops early"
  }

  # A new task that refuses its settings (services/api/src/lib/startSettings.ts) never gets healthy.
  assert {
    condition     = one(aws_ecs_service.api[0].deployment_circuit_breaker).enable && one(aws_ecs_service.api[0].deployment_circuit_breaker).rollback
    error_message = "a deployment whose new tasks don't start goes back by itself, while the old tasks keep serving"
  }
}

# With two tasks and 100% kept healthy, anything below 150% rounds down to no new task: the deployment would hang.
run "api_deployment_ceiling_leaves_room_for_one_task" {
  command = plan

  variables {
    api_image                      = "example/api:test"
    allowed_cidrs                  = ["203.0.113.7/32"]
    api_deployment_maximum_percent = 140
  }

  expect_failures = [var.api_deployment_maximum_percent]
}

# 10 Dec: real sandbox SMS from Frankfurt to verified destination numbers, no simulator or mirror.
run "staging_sms_real_frankfurt_sandbox" {
  command = apply

  variables {
    environment         = "staging"
    region              = "eu-north-1"
    api_image           = "example/api:test"
    allowed_account_ids = ["000000000000"]
    allowed_cidrs       = ["203.0.113.7/32"]
    staging_sms = {
      sms_region           = "eu-central-1"
      allowed_countries    = "AE,QA,EG"
      code_hmac_secret_arn = "arn:aws:secretsmanager:eu-north-1:000000000000:secret:osra-staging/sms-code-hmac-AbC123"
    }
  }

  assert {
    condition = alltrue([
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "SMS_PROVIDER"]) == "aws",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "AWS_SMS_REGION"]) == "eu-central-1",
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "SMS_ALLOWED_COUNTRIES"]) == "AE,QA,EG",
      length([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x if x.name == "SMS_ORIGINATION_IDENTITY"]) == 0,
      length([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x if x.name == "OSRA_STAGING_SMS_EMAIL_MIRROR"]) == 0,
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x.valueFrom if x.name == "SMS_CODE_HMAC_SECRET"]) == "arn:aws:secretsmanager:eu-north-1:000000000000:secret:osra-staging/sms-code-hmac-AbC123",
      strcontains(aws_iam_role_policy.staging_api_sms_and_ses[0].policy, "arn:aws:sms-voice:eu-central-1:000000000000:*"),
      strcontains(aws_iam_role_policy.staging_sms_api_execution[0].policy, "osra-staging/sms-code-hmac-AbC123"),
    ])
    error_message = "real staging SMS must send from Frankfurt with the code HMAC secret, the country list, and no simulator identity or mirror"
  }
}

run "staging_sms_refuses_other_sms_region" {
  command = plan

  variables {
    environment         = "staging"
    region              = "eu-north-1"
    api_image           = "example/api:test"
    allowed_account_ids = ["000000000000"]
    allowed_cidrs       = ["203.0.113.7/32"]
    staging_sms = {
      sms_region = "us-east-1"
    }
  }

  expect_failures = [var.staging_sms]
}

run "production_ai_engine_is_private_and_pinned" {
  command = apply

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  assert {
    condition = (
      length(aws_route_table.ai_engine[0].route) == 0 &&
      aws_ecs_service.ai_engine[0].network_configuration[0].assign_public_ip == false &&
      toset(aws_ecs_service.ai_engine[0].network_configuration[0].subnets) == toset(aws_subnet.ai_engine[*].id)
    )
    error_message = "the AI service must run in subnets with no route out of the VPC"
  }
  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.ai_engine_from_api[0].referenced_security_group_id == aws_security_group.api.id &&
      aws_vpc_security_group_egress_rule.ai_engine_to_endpoints[0].cidr_ipv4 == null &&
      aws_vpc_security_group_egress_rule.ai_engine_to_s3[0].cidr_ipv4 == null
    )
    error_message = "only the API may call the AI service, and it may call only the private AWS endpoints"
  }
  assert {
    condition = jsondecode(aws_iam_role_policy.ai_engine_task[0].policy).Statement == [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = ["arn:aws:s3:::osra-production-ai-releases-000000000000/own-model/*"]
    }]
    error_message = "the AI service may read released models and nothing else (no Bedrock, ADR-0077 D1)"
  }
  assert {
    condition = (
      toset(keys(aws_vpc_endpoint.ai_engine)) == toset(["ecr.api", "ecr.dkr", "logs"]) &&
      length(aws_vpc_endpoint.staging_qa_bedrock) == 0
    )
    error_message = "production must have no Bedrock endpoint"
  }
  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.ai_engine[0].container_definitions)[0].image == "000000000000.dkr.ecr.eu-central-1.amazonaws.com/osra-production/ai-engine@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" &&
      strcontains(jsondecode(aws_ecs_task_definition.ai_engine[0].container_definitions)[0].healthCheck.command[3], "/health/ready") &&
      { for x in jsondecode(aws_ecs_task_definition.ai_engine[0].container_definitions)[0].environment : x.name => x.value } == {
        OSRA_DEPLOYMENT_SCOPE   = "production"
        OSRA_AI_RELEASE         = "release-test.json"
        OSRA_AI_RELEASE_SHA256  = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        OSRA_AI_APPROVAL_SHA256 = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
        OSRA_AI_RELEASE_BUCKET  = "osra-production-ai-releases-000000000000"
      }
    )
    error_message = "the AI task must run a pinned image and release, and count as healthy only when its models have proved themselves"
  }
  assert {
    condition = (
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "AI_ENGINE_URL"]) == "http://ai.osra-production.internal:8000" &&
      one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "OSRA_AI_ACCEPTED_CONFIG_SHA256"]) == "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd,cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    )
    error_message = "the API must get the private address and the serving configurations it accepts"
  }
  # The whole list, so a new name fails this test until someone changes it here on purpose.
  assert {
    condition = setsubtract(aws_route53_resolver_firewall_domain_list.allowed[0].domains, [
      "${aws_db_instance.main.address}.", "${aws_elasticache_replication_group.main.primary_endpoint_address}.",
      ]) == toset([
      "email.eu-central-1.amazonaws.com.", "secretsmanager.eu-central-1.amazonaws.com.", "logs.eu-central-1.amazonaws.com.",
      "api.ecr.eu-central-1.amazonaws.com.", "000000000000.dkr.ecr.eu-central-1.amazonaws.com.",
      "prod-eu-central-1-starport-layer-bucket.s3.eu-central-1.amazonaws.com.",
      "ai.osra-production.internal.", "osra-production-ai-releases-000000000000.s3.eu-central-1.amazonaws.com.",
    ])
    error_message = "with both push settings off, production may look up only the reviewed names and no push provider (ADR-0077 D1)"
  }
  assert {
    condition = (
      aws_route53_resolver_firewall_rule.allow[0].action == "ALLOW" &&
      aws_route53_resolver_firewall_rule.block[0].action == "BLOCK" &&
      aws_route53_resolver_firewall_rule.allow[0].priority < aws_route53_resolver_firewall_rule.block[0].priority &&
      aws_route53_resolver_firewall_domain_list.everything[0].domains == toset(["*."]) &&
      aws_route53_resolver_firewall_config.main[0].firewall_fail_open == "DISABLED" &&
      aws_route53_resolver_firewall_rule_group_association.main[0].vpc_id == aws_vpc.main.id
    )
    error_message = "every other name must be refused, also when the DNS firewall itself fails"
  }
  assert {
    condition = (
      aws_appautoscaling_scheduled_action.team_proof_ends[0].schedule == "at(2027-01-02T23:59:00)" &&
      aws_appautoscaling_scheduled_action.team_proof_ends[0].timezone == "Asia/Dubai" &&
      tonumber(aws_appautoscaling_scheduled_action.team_proof_ends[0].scalable_target_action[0].max_capacity) == 0
    )
    error_message = "the API must stop by itself when the team's proof ends"
  }
}

run "production_dns_list_adds_google_push_only_when_on" {
  command = apply

  variables {
    push_enabled             = true
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  assert {
    condition = setsubtract(aws_route53_resolver_firewall_domain_list.allowed[0].domains, [
      "${aws_db_instance.main.address}.", "${aws_elasticache_replication_group.main.primary_endpoint_address}.",
      ]) == toset([
      "oauth2.googleapis.com.", "fcm.googleapis.com.",
      "email.eu-central-1.amazonaws.com.", "secretsmanager.eu-central-1.amazonaws.com.", "logs.eu-central-1.amazonaws.com.",
      "api.ecr.eu-central-1.amazonaws.com.", "000000000000.dkr.ecr.eu-central-1.amazonaws.com.",
      "prod-eu-central-1-starport-layer-bucket.s3.eu-central-1.amazonaws.com.",
      "ai.osra-production.internal.", "osra-production-ai-releases-000000000000.s3.eu-central-1.amazonaws.com.",
    ])
    error_message = "Android push adds its two names and nothing else (ADR-0077 D1)"
  }
}

run "production_refuses_the_sandbox_push_address" {
  command = plan

  variables {
    apns_enabled             = true
    apns_key_id              = "KEY1234567"
    apns_team_id             = "TEAM123456"
    apns_env                 = "sandbox"
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  expect_failures = [aws_ecs_task_definition.api]
}

run "production_refuses_push_ids_from_the_stored_value" {
  command = plan

  variables {
    apns_enabled             = true
    apns_secret_json         = true
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  expect_failures = [aws_ecs_task_definition.api]
}

run "production_dns_list_adds_apple_push_only_when_on" {
  command = apply

  variables {
    apns_enabled             = true
    apns_key_id              = "KEY1234567"
    apns_team_id             = "TEAM123456"
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  assert {
    condition = setsubtract(aws_route53_resolver_firewall_domain_list.allowed[0].domains, [
      "${aws_db_instance.main.address}.", "${aws_elasticache_replication_group.main.primary_endpoint_address}.",
      ]) == toset([
      "api.push.apple.com.",
      "email.eu-central-1.amazonaws.com.", "secretsmanager.eu-central-1.amazonaws.com.", "logs.eu-central-1.amazonaws.com.",
      "api.ecr.eu-central-1.amazonaws.com.", "000000000000.dkr.ecr.eu-central-1.amazonaws.com.",
      "prod-eu-central-1-starport-layer-bucket.s3.eu-central-1.amazonaws.com.",
      "ai.osra-production.internal.", "osra-production-ai-releases-000000000000.s3.eu-central-1.amazonaws.com.",
    ])
    error_message = "Apple push adds its own name and nothing else (ADR-0077 D1)"
  }
}

run "production_ai_engine_must_be_accepted_by_the_api" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"]
    }
  }

  expect_failures = [var.ai_engine]
}

run "production_closed_exit_is_the_only_way_out" {
  command = apply

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    closed_exit              = true
    push_enabled             = true
    test_plan_time           = "2027-01-05T08:00:00Z"
    apns_enabled             = true
    apns_key_id              = "KEY1234567"
    apns_team_id             = "TEAM123456"
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  assert {
    condition = (
      length(aws_nat_gateway.main) == 0 && length(aws_eip.nat) == 0 && length(aws_route_table.private) == 0 &&
      length(aws_route_table.closed[0].route) == 0 &&
      alltrue([for a in aws_route_table_association.private : a.route_table_id == aws_route_table.closed[0].id]) &&
      toset(aws_ecs_service.api[0].network_configuration[0].subnets) == toset(aws_subnet.private[*].id) &&
      aws_ecs_service.api[0].network_configuration[0].assign_public_ip == false
    )
    error_message = "the API's subnets must have no route out of the VPC"
  }
  assert {
    condition = (
      aws_vpc_security_group_egress_rule.api_https.cidr_ipv4 == null &&
      aws_vpc_security_group_egress_rule.api_https.referenced_security_group_id == aws_security_group.ai_engine_endpoints[0].id &&
      aws_vpc_security_group_egress_rule.api_to_s3[0].cidr_ipv4 == null &&
      aws_vpc_security_group_egress_rule.api_to_exit[0].referenced_security_group_id == aws_security_group.exit[0].id
    )
    error_message = "the API may open connections only to named services inside the VPC"
  }
  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.exit_from_api[0].referenced_security_group_id == aws_security_group.api.id &&
      aws_vpc_security_group_ingress_rule.exit_from_api[0].cidr_ipv4 == null &&
      toset(aws_ecs_service.exit[0].network_configuration[0].security_groups) == toset([aws_security_group.exit[0].id]) &&
      aws_ecs_task_definition.exit[0].task_role_arn == null && length(aws_iam_role.exit_task) == 0 &&
      jsondecode(aws_iam_role_policy.exit_push_keys[0].policy).Statement == [{
        Sid      = "ReadPushKeys"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = ["arn:aws:secretsmanager:eu-central-1:000000000000:secret:fcm", "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apns"]
      }]
    )
    error_message = "only the API may use the exit, and the exit may read the two push keys and nothing else"
  }
  # The whole list, so a new setting fails this test until someone changes it here on purpose.
  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.exit[0].container_definitions)[0].command == ["node", "dist/egress/sender.js"] &&
      { for x in jsondecode(aws_ecs_task_definition.exit[0].container_definitions)[0].environment : x.name => x.value } == {
        NODE_ENV              = "production"
        APNS_KEY_ID           = "KEY1234567"
        APNS_TEAM_ID          = "TEAM123456"
        APNS_BUNDLE_ID        = one([for x in jsondecode(aws_ecs_task_definition.exit[0].container_definitions)[0].environment : x.value if x.name == "APNS_BUNDLE_ID"])
        APNS_DEVICE_BUNDLE_ID = one([for x in jsondecode(aws_ecs_task_definition.exit[0].container_definitions)[0].environment : x.value if x.name == "APNS_DEVICE_BUNDLE_ID"])
        APNS_ENV              = "production"
      } &&
      toset([for x in jsondecode(aws_ecs_task_definition.exit[0].container_definitions)[0].secrets : x.name]) == toset(["FCM_SERVICE_ACCOUNT_JSON", "APNS_KEY_P8"])
    )
    error_message = "the exit runs the push sender, with the push settings and keys only"
  }
  assert {
    condition = (
      length([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets : x if contains(["FCM_SERVICE_ACCOUNT_JSON", "APNS_KEY_P8"], x.name)]) == 0 &&
      [for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name if startswith(x.name, "APNS_")] == ["APNS_DEVICE_BUNDLE_ID"]
    )
    error_message = "behind the closed exit the API holds no push key"
  }
  assert {
    condition     = one([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.value if x.name == "OSRA_PUSH_SENDER_URL"]) == "http://exit.osra-production.internal:3128"
    error_message = "the API must be told where the exit is"
  }
  assert {
    condition = (
      toset(keys(aws_vpc_endpoint.ai_engine)) == toset(["ecr.api", "ecr.dkr", "logs", "secretsmanager", "email"]) &&
      alltrue([for e in aws_vpc_endpoint.ai_engine : jsondecode(e.policy).Statement == [{
        Sid       = "OwnAccountOnly"
        Effect    = "Allow"
        Principal = "*"
        Action    = "*"
        Resource  = "*"
        Condition = { StringEquals = { "aws:PrincipalAccount" = "000000000000" } }
      }]]) &&
      contains(aws_vpc_endpoint.ai_engine_s3[0].route_table_ids, aws_route_table.closed[0].id)
    )
    error_message = "AWS must be reached privately, by our own account's identities only, and never Bedrock"
  }
  assert {
    condition = (
      contains(aws_route53_resolver_firewall_domain_list.allowed[0].domains, "exit.osra-production.internal.") &&
      length(aws_appautoscaling_scheduled_action.team_proof_ends) == 0 &&
      aws_cloudwatch_metric_alarm.exit["refused"].threshold == 0 &&
      aws_cloudwatch_metric_alarm.exit_down[0].treat_missing_data == "breaching"
    )
    error_message = "the exit's own name must resolve, the proof's end date no longer applies, and a refusal or a missing exit rings"
  }
  assert {
    condition = (
      toset([for f in aws_flow_log.blocked : f.subnet_id]) == toset(concat(aws_subnet.private[*].id, aws_subnet.ai_engine[*].id)) &&
      alltrue([for f in aws_flow_log.blocked : f.traffic_type == "REJECT"]) &&
      startswith(aws_vpc.main.cidr_block, "10.20.") && strcontains(aws_cloudwatch_log_metric_filter.blocked[0].pattern, "dst != \"10.20.*\"") &&
      aws_cloudwatch_metric_alarm.blocked[0].threshold == 0
    )
    error_message = "a task that tries an outside address directly must be logged and ring"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.exit_volume["burst"].threshold == 100 && aws_cloudwatch_metric_alarm.exit_volume["hour"].threshold == 400
    error_message = "an unusual number of pushes must ring"
  }
}

run "play_payments_go_through_the_closed_exit" {
  command = apply

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    closed_exit              = true
    push_enabled             = true
    test_plan_time           = "2027-01-05T08:00:00Z"
    apns_enabled             = true
    apns_key_id              = "KEY1234567"
    apns_team_id             = "TEAM123456"
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
    play_billing = {
      wif_provider               = "projects/123456789/locations/global/workloadIdentityPools/osra-production/providers/aws"
      service_account_email      = "play-billing@osra-test.iam.gserviceaccount.com"
      rtdn_audience              = "https://api.example.com/v1/billing/google/rtdn"
      rtdn_service_account_email = "play-push@osra-test.iam.gserviceaccount.com"
    }
  }

  assert {
    condition = (
      aws_iam_role.exit_task[0].name == "osra-production-exit" &&
      aws_ecs_task_definition.exit[0].task_role_arn == aws_iam_role.exit_task[0].arn &&
      output.play_billing_role_arn == aws_iam_role.exit_task[0].arn &&
      length(aws_iam_role.api_billing) == 0 &&
      aws_ecs_task_definition.api.task_role_arn == "arn:aws:iam::000000000000:role/osra-production-api-task"
    )
    error_message = "Google must recognise the exit's own role, and the API keeps its one reviewed role (#637)"
  }
  assert {
    condition = (
      toset([for x in jsondecode(aws_ecs_task_definition.exit[0].container_definitions)[0].environment : x.name if startswith(x.name, "PLAY_")]) == toset(["PLAY_PACKAGE_NAME", "PLAY_WIF_PROVIDER", "PLAY_SERVICE_ACCOUNT_EMAIL"]) &&
      toset([for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name if startswith(x.name, "PLAY_")]) == toset(["PLAY_PACKAGE_NAME", "PLAY_RTDN_AUDIENCE", "PLAY_RTDN_SERVICE_ACCOUNT_EMAIL"])
    )
    error_message = "the exit signs in to Google; the API knows only that Play is on and who sends its notices"
  }
  assert {
    condition = (
      toset([for d in aws_route53_resolver_firewall_domain_list.allowed[0].domains : d if endswith(d, "googleapis.com.")]) == toset([
        "oauth2.googleapis.com.", "fcm.googleapis.com.",
        "sts.googleapis.com.", "iamcredentials.googleapis.com.", "androidpublisher.googleapis.com.", "www.googleapis.com.",
      ]) &&
      aws_cloudwatch_metric_alarm.exit["billing"].threshold == 0
    )
    error_message = "Play adds four reviewed names, and a question that Google does not answer rings"
  }
}

run "closed_exit_needs_the_private_aws_endpoints" {
  command = plan

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    closed_exit              = true
    push_enabled             = true
    test_plan_time           = "2027-01-05T08:00:00Z"
    apns_enabled             = true
    apns_key_id              = "KEY1234567"
    apns_team_id             = "TEAM123456"
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
  }

  expect_failures = [var.closed_exit]
}

run "staging_cache_credit_alarm_tells_nobody" {
  command = plan

  variables {
    api_image = "example/api:test"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.redis_cpu_credits) == 1 && length(coalesce(aws_cloudwatch_metric_alarm.redis_cpu_credits[0].alarm_actions, [])) == 0
    error_message = "staging has one alarm on low CPU credits, for its one cache node, and it sends nothing"
  }
}

run "a_cache_node_without_credits_has_no_credit_alarm" {
  command = plan

  variables {
    api_image       = "example/api:test"
    redis_node_type = "cache.m7g.large"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.redis_cpu_credits) == 0
    error_message = "a cache node that is not burstable has no CPU credits, so there is nothing to watch"
  }
}

run "staging_has_no_closed_exit" {
  command = plan

  variables {
    api_image    = "example/api:test"
    closed_exit  = true
    push_enabled = true
  }

  expect_failures = [var.closed_exit]
}

run "staging_dns_is_not_filtered" {
  command = plan

  variables {
    api_image = "example/api:test"
  }

  assert {
    condition     = length(aws_route53_resolver_firewall_rule_group_association.main) == 0 && length(aws_route53_resolver_query_log_config.main) == 0
    error_message = "the DNS allow-list is production's only; staging still reaches its evaluation providers"
  }
}

run "production_api_cannot_return_after_the_team_proof" {
  command = plan

  variables {
    test_plan_time           = "2027-01-02T20:00:00Z"
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  expect_failures = [terraform_data.production_guard]
}

run "production_ai_engine_without_an_approval_serves_nothing" {
  command = apply

  variables {
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  assert {
    condition = (
      aws_ecs_service.ai_engine[0].desired_count == 0 &&
      !contains([for x in jsondecode(aws_ecs_task_definition.ai_engine[0].container_definitions)[0].environment : x.name], "OSRA_AI_APPROVAL_SHA256")
    )
    error_message = "an unapproved release may only be proved in a one-off task, never served"
  }
}

run "staging_refuses_the_production_ai_engine" {
  command = plan

  variables {
    api_image = "example/api:test"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  expect_failures = [var.ai_engine]
}

run "roles_have_no_upper_limit_by_default" {
  command = apply

  variables {
    environment           = "loadtest"
    api_image             = "example/api:test"
    loadtest_mode         = true
    allowed_cidrs         = ["203.0.113.7/32"]
    base_state_key        = "loadtest/base/terraform.tfstate"
    loadtest_deadline_utc = "2026-12-01T05:00:00"
  }

  assert {
    condition     = aws_iam_role.loadtest_runner[0].permissions_boundary == null && aws_iam_role.loadtest_guard[0].permissions_boundary == null
    error_message = "without the setting the roles stay as they are"
  }
}

run "roles_take_the_upper_limit" {
  command = apply

  variables {
    environment              = "loadtest"
    api_image                = "example/api:test"
    loadtest_mode            = true
    allowed_cidrs            = ["203.0.113.7/32"]
    base_state_key           = "loadtest/base/terraform.tfstate"
    loadtest_deadline_utc    = "2026-12-01T05:00:00"
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/team/test-limit"
  }

  assert {
    condition = alltrue([for role in [aws_iam_role.loadtest_runner[0], aws_iam_role.loadtest_guard[0]] :
      role.permissions_boundary == "arn:aws:iam::000000000000:policy/team/test-limit"
    ])
    error_message = "the load test's roles carry the upper limit"
  }

  # Mutant: a new role without the line. Counted in the source, so it also covers roles that are off in this run.
  assert {
    condition = alltrue([for f in fileset(path.module, "*.tf") :
      length(regexall("(?m)^resource \"aws_iam_role\" ", file("${path.module}/${f}"))) == length(regexall("(?m)^  permissions_boundary += var\\.permissions_boundary_arn", file("${path.module}/${f}")))
    ])
    error_message = "every role of this stack takes the upper limit from permissions_boundary_arn"
  }
}

run "role_upper_limit_must_be_a_policy_arn" {
  command = plan

  variables {
    api_image                = "example/api:test"
    permissions_boundary_arn = "osra-limit"
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "role_upper_limit_needs_a_policy_name" {
  command = plan

  variables {
    api_image                = "example/api:test"
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/team/"
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "restore_record_works_behind_the_closed_exit" {
  command = apply

  override_data {
    target = data.terraform_remote_state.base
    values = {
      outputs = {
        certificate_arn                = "arn:aws:acm:eu-central-1:000000000000:certificate/test"
        domain_name                    = "api.example.test"
        hosted_zone_id                 = "ZTEST"
        execution_role_arn             = "arn:aws:iam::000000000000:role/test-execution"
        api_task_role_arn              = "arn:aws:iam::000000000000:role/osra-production-api-task"
        database_url_secret_arn        = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:db"
        jwt_secret_arn                 = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:jwt"
        vault_key_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:vault"
        demo_password_secret_arn       = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:demo"
        fcm_service_account_secret_arn = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:fcm"
        apns_key_p8_secret_arn         = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apns"
        log_group_name                 = "/ecs/test-api"
        internal_hmac_secret_arn       = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:hmac"
        execution_role_name            = "test-execution"
        api_db_password_secret_arn     = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:apidb"
        redis_url_secret_arn           = "arn:aws:secretsmanager:eu-central-1:000000000000:secret:redisurl"
        ai_engine_repository_url       = "000000000000.dkr.ecr.eu-central-1.amazonaws.com/osra-production/ai-engine"
        ai_release_bucket              = "osra-production-ai-releases-000000000000"
        restore_record_bucket          = "osra-production-restore-record-000000000000"
      }
    }
  }

  variables {
    restore_record_enabled   = true
    restore_id               = "2027-01-06-a"
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    closed_exit              = true
    push_enabled             = true
    test_plan_time           = "2027-01-05T08:00:00Z"
    apns_enabled             = true
    apns_key_id              = "KEY1234567"
    apns_team_id             = "TEAM123456"
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  assert {
    condition = { for x in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : x.name => x.value if startswith(x.name, "RESTORE_") } == {
      RESTORE_RECORD_BUCKET = "osra-production-restore-record-000000000000"
      RESTORE_ID            = "2027-01-06-a"
    }
    error_message = "the API must be told the bucket and the word of the last restore"
  }
  assert {
    condition     = contains(aws_route53_resolver_firewall_domain_list.allowed[0].domains, "osra-production-restore-record-000000000000.s3.eu-central-1.amazonaws.com.")
    error_message = "the bucket's name must resolve"
  }
  assert {
    condition = jsondecode(aws_vpc_endpoint.ai_engine_s3[0].policy).Statement[1] == {
      Sid       = "RestoreRecord"
      Effect    = "Allow"
      Principal = "*"
      Action    = ["s3:GetObject", "s3:PutObject", "s3:ListBucket"]
      Resource  = ["arn:aws:s3:::osra-production-restore-record-000000000000", "arn:aws:s3:::osra-production-restore-record-000000000000/restore-record/*"]
    }
    error_message = "the private way to S3 must allow this one bucket, without delete"
  }
  assert {
    condition = (
      { for k, f in aws_cloudwatch_log_metric_filter.restore_record : k => f.pattern } == { "restore-record-late" = "restore_record_late", "restore-record-closed" = "\"restore record:\"" } &&
      alltrue([for a in aws_cloudwatch_metric_alarm.restore_record : a.threshold == 0 && length(a.alarm_actions) > 0])
    )
    error_message = "a record that is late or does not fit must ring"
  }
}

run "restore_record_needs_the_bucket_first" {
  command = plan

  variables {
    restore_record_enabled   = true
    environment              = "production"
    region                   = "eu-central-1"
    api_image                = "example/api:test"
    api_cpu                  = 1024
    api_memory               = 2048
    api_min_count            = 2
    api_max_count            = 6
    nat_gateway_count        = 2
    closed_exit              = true
    push_enabled             = true
    test_plan_time           = "2027-01-05T08:00:00Z"
    apns_enabled             = true
    apns_key_id              = "KEY1234567"
    apns_team_id             = "TEAM123456"
    db_instance_class        = "db.t4g.small"
    db_multi_az              = true
    db_allocated_storage     = 50
    db_max_allocated_storage = 200
    db_backup_retention_days = 14
    db_deletion_protection   = true
    db_skip_final_snapshot   = false
    db_performance_insights  = true
    redis_num_nodes          = 2
    redis_failover           = true
    redis_transit_encryption = true
    alb_deletion_protection  = true
    waf_enabled              = true
    alarms_enabled           = true
    alarm_email              = "alerts@example.test"
    alarm_email_secondary    = "oncall@example.test"
    secrets_out_of_band      = true
    audit_logs_enabled       = true
    db_customer_kms_key      = true
    backup_copy_account_id   = "111111111111"
    backup_copy_vault_arn    = "arn:aws:backup:eu-west-1:111111111111:backup-vault:osra-production-copy"
    cors_origin              = "https://app.example.test"
    allowed_account_ids      = ["000000000000"]
    assume_role_arn          = "arn:aws:iam::000000000000:role/test-deploy"
    ai_engine = {
      image_digest           = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      release                = "release-test.json"
      release_sha256         = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      approval_sha256        = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
      serving_config_sha256  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      accepted_config_sha256 = ["dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"]
    }
  }

  expect_failures = [terraform_data.production_guard]
}

run "a_restored_database_keeps_its_new_name" {
  command = plan

  variables {
    api_image      = "example/api:test"
    db_restored_as = "r20270106"
  }

  assert {
    condition     = endswith(aws_db_instance.main.identifier, "-postgres-r20270106")
    error_message = "the restored database must keep the name it was restored under"
  }
}

run "the_restored_name_is_one_short_word" {
  command = plan

  variables {
    api_image      = "example/api:test"
    db_restored_as = "-Old"
  }

  expect_failures = [var.db_restored_as]
}

run "restore_id_needs_the_record" {
  command = plan

  variables {
    api_image  = "example/api:test"
    restore_id = "2027-01-06-a"
  }

  expect_failures = [var.restore_id]
}

run "staging_has_no_restore_record" {
  command = plan

  variables {
    api_image              = "example/api:test"
    restore_record_enabled = true
  }

  expect_failures = [var.restore_record_enabled]
}
