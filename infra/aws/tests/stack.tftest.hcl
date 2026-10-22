# `tofu test` - runs the whole stack against MOCK providers: nothing talks to AWS, no credentials
# needed. It checks that every expression evaluates (for_each maps, the LiveKit user data template,
# the container definitions) and the design rules we care about.
#
#   cd infra/aws && tofu init -backend=false && tofu test

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  mock_resource "aws_db_instance" {
    defaults = {
      address = "blinder.abcdefghij.eu-central-1.rds.amazonaws.com"
      port    = 5432
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:eu-central-1:123456789012:secret:rds!db-0000-abcdef"
        kms_key_id    = ""
        secret_status = "active"
      }]
    }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "3.121.5.9", allocation_id = "eipalloc-0123456789abcdef0" }
  }
  mock_resource "aws_msk_cluster" {
    defaults = {
      bootstrap_brokers_tls = "b-1.blinder.abc.kafka.eu-central-1.amazonaws.com:9094,b-2.blinder.abc.kafka.eu-central-1.amazonaws.com:9094"
    }
  }
  mock_resource "aws_cloudfront_distribution" {
    defaults = { domain_name = "d111111abcdef8.cloudfront.net" }
  }
  mock_resource "aws_lb" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:eu-central-1:123456789012:loadbalancer/app/blinder-internal/50dc6c495c0c9188"
      arn_suffix = "app/blinder-internal/50dc6c495c0c9188"
      dns_name   = "internal-blinder-internal-123.eu-central-1.elb.amazonaws.com"
    }
  }
  mock_resource "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:eu-central-1:123456789012:repository/blinder-server"
      repository_url = "123456789012.dkr.ecr.eu-central-1.amazonaws.com/blinder-server"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::blinder-bucket" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:eu-central-1:123456789012:secret:blinder/app-AbCdEf" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/blinder-role" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::123456789012:instance-profile/blinder-livekit-host" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_msk_configuration" {
    defaults = { arn = "arn:aws:kafka:eu-central-1:123456789012:configuration/blinder-kafka/abc-1", latest_revision = 1 }
  }
  mock_resource "aws_service_discovery_http_namespace" {
    defaults = { arn = "arn:aws:servicediscovery:eu-central-1:123456789012:namespace/ns-abcdefghijklmnop" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-central-1:123456789012:targetgroup/blinder/73e2d6bc24d8a067" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-central-1:123456789012:listener/app/blinder-internal/50dc6c495c0c9188/f2f7dc8efc522ab2" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-central-1:123456789012:blinder-alerts" }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = { id = "arn:aws:ecs:eu-central-1:123456789012:cluster/blinder", arn = "arn:aws:ecs:eu-central-1:123456789012:cluster/blinder" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:eu-central-1:123456789012:task-definition/blinder-api:1" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-central-1:123456789012:log-group:/blinder/x" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"

  mock_resource "aws_wafv2_web_acl" {
    defaults = { arn = "arn:aws:wafv2:us-east-1:123456789012:global/webacl/blinder-edge/a1b2c3d4-5678-90ab-cdef-EXAMPLE11111" }
  }
}

mock_provider "random" {}

run "running_stack" {
  command = apply

  assert {
    condition     = length(aws_subnet.private) == 2 && length(aws_subnet.public) == 2
    error_message = "two availability zones, public and private subnets in each"
  }

  assert {
    condition     = aws_lb.main.internal
    error_message = "the load balancer must be internal (CloudFront reaches it through a VPC origin)"
  }

  assert {
    condition     = local.livekit_host == "live.3-121-5-9.sslip.io" && local.livekit_url == "wss://live.3-121-5-9.sslip.io"
    error_message = "LiveKit's free HTTPS name is built from the Elastic IP"
  }

  assert {
    condition     = local.app_url == "https://d111111abcdef8.cloudfront.net"
    error_message = "the app URL is the CloudFront name"
  }

  assert {
    condition = alltrue([for name in ["DB_HOST", "DB_SSL", "S3_CREDENTIALS", "KAFKA_BOOTSTRAP", "KAFKA_SECURITY_PROTOCOL", "QDRANT_URL", "LIVEKIT_URL", "APPLE_AUDIENCE", "COOKIE_SECURE", "HF_HUB_OFFLINE"] :
    contains([for e in local.server_environment : e.name], name)])
    error_message = "the server environment is missing a setting"
  }

  assert {
    condition = (
      contains([for s in local.server_secrets : s.name], "DB_PASSWORD") &&
      contains([for s in local.server_secrets : s.name], "ANTHROPIC_API_KEY") &&
      !contains([for e in local.server_environment : e.name], "ANTHROPIC_API_KEY")
    )
    error_message = "keys must come from Secrets Manager, never from plain environment variables"
  }

  assert {
    condition     = aws_ecs_service.fixed["ingest"].deployment_maximum_percent == 100 && aws_ecs_service.fixed["ingest"].deployment_minimum_healthy_percent == 0
    error_message = "two ingest tasks must never run at once (frames would be stored twice)"
  }

  assert {
    condition     = aws_ecs_service.qdrant.deployment_maximum_percent == 100
    error_message = "two Qdrant tasks would split the vectors"
  }

  assert {
    condition     = aws_ecs_service.scaled["api"].desired_count == 2 && aws_appautoscaling_target.scaled["api"].max_capacity == 6
    error_message = "the API runs 2 tasks and scales to 6"
  }

  assert {
    condition     = one([for s in aws_ecs_service.fixed["worker-objects"].capacity_provider_strategy : s.capacity_provider]) == "FARGATE_SPOT"
    error_message = "workers run on Fargate Spot by default"
  }

  assert {
    condition     = jsondecode(aws_ecs_task_definition.server["api"].container_definitions)[0].command == ["blinder", "api", "--migrate"]
    error_message = "the API container runs migrations at start"
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.frames.rule[0].expiration[0].days == 1
    error_message = "frame images must expire after one day at most"
  }

  assert {
    condition     = aws_db_instance.main.storage_encrypted && !aws_db_instance.main.publicly_accessible && aws_db_instance.main.manage_master_user_password
    error_message = "the database is encrypted, private, and its password is managed by RDS"
  }

  assert {
    condition     = strcontains(base64decode(aws_launch_template.livekit.user_data), "live.3-121-5-9.sslip.io") && strcontains(base64decode(aws_launch_template.livekit.user_data), "--node-ip \"3.121.5.9\"")
    error_message = "the LiveKit user data must carry its name and advertise the Elastic IP"
  }

  assert {
    condition     = aws_launch_template.livekit.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 only on the LiveKit host"
  }

  assert {
    condition     = length(aws_wafv2_web_acl.edge) == 0 && length(aws_sns_topic_subscription.email) == 0
    error_message = "WAF and email alerts are off by default"
  }
}

run "paused_stack" {
  command = apply

  variables {
    paused = true
  }

  assert {
    condition     = alltrue([for s in aws_ecs_service.fixed : s.desired_count == 0]) && aws_ecs_service.dashboard.desired_count == 0 && aws_ecs_service.qdrant.desired_count == 0
    error_message = "paused: every fixed-size service at 0 tasks"
  }

  assert {
    condition     = alltrue([for t in aws_appautoscaling_target.scaled : t.min_capacity == 0 && t.max_capacity == 0])
    error_message = "paused: autoscaling takes the API and workers to 0"
  }

  assert {
    condition     = aws_autoscaling_group.livekit.desired_capacity == 0
    error_message = "paused: the LiveKit host is off"
  }

  assert {
    condition     = alltrue([for a in aws_cloudwatch_metric_alarm.service_down : !a.actions_enabled])
    error_message = "paused: alarms do not page anyone"
  }
}

run "high_availability_options" {
  command = apply

  variables {
    single_nat_gateway = false
    workers_on_spot    = false
    enable_waf         = true
    alert_email        = "team@example.com"
  }

  assert {
    condition     = length(aws_nat_gateway.main) == 2
    error_message = "one NAT gateway per availability zone"
  }

  assert {
    condition     = one([for s in aws_ecs_service.fixed["worker-objects"].capacity_provider_strategy : s.capacity_provider]) == "FARGATE"
    error_message = "workers_on_spot = false puts the workers on regular Fargate"
  }

  assert {
    condition     = length(aws_wafv2_web_acl.edge) == 1 && length(aws_sns_topic_subscription.email) == 1
    error_message = "WAF and email alerts can be turned on"
  }
}
