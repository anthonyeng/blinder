# The containers: one ECS cluster on Fargate (x86_64, private subnets, no public IPs).
# One server image runs every Python service with a different command; the dashboard and Qdrant
# have their own images. Logs go to CloudWatch (/blinder/<service>).

locals {
  app_domain   = aws_cloudfront_distribution.app.domain_name
  app_url      = "https://${local.app_domain}"
  livekit_host = "live.${replace(aws_eip.livekit.public_ip, ".", "-")}.sslip.io"
  livekit_url  = "wss://${local.livekit_host}"
  namespace    = "${var.name}.local"

  server_image    = "${aws_ecr_repository.repo["server"].repository_url}:${var.image_tag}"
  dashboard_image = "${aws_ecr_repository.repo["dashboard"].repository_url}:${var.image_tag}"

  # The Python services. `role` picks the task role (least privilege on the frames bucket),
  # `single` = never two at once (deploys stop the old task first), `autoscale` = CPU target tracking.
  server_services = {
    api = {
      command   = ["blinder", "api", "--migrate"] # migrations take a Postgres advisory lock
      cpu       = 1024
      memory    = 4096
      desired   = 2
      port      = 8000
      spot      = false
      role      = "api"
      single    = false
      autoscale = { min = 2, max = 6, cpu = 60 }
    }
    ingest = {
      command   = ["blinder", "ingest"]
      cpu       = 1024
      memory    = 2048
      desired   = 1
      port      = null
      spot      = false
      role      = "ingest"
      single    = true # one LiveKit subscriber, or every frame would be stored twice
      autoscale = null
    }
    worker-ocr = {
      command   = ["blinder", "worker", "ocr"]
      cpu       = 2048
      memory    = 4096
      desired   = 1
      port      = null
      spot      = true
      role      = "worker"
      single    = false
      autoscale = { min = 1, max = 3, cpu = 70 }
    }
    worker-objects = {
      command   = ["blinder", "worker", "objects"]
      cpu       = 1024
      memory    = 2048
      desired   = 1
      port      = null
      spot      = true
      role      = "worker"
      single    = false
      autoscale = null
    }
    worker-embed = {
      command   = ["blinder", "worker", "embed"]
      cpu       = 2048
      memory    = 4096
      desired   = 1
      port      = null
      spot      = true
      role      = "worker"
      single    = false
      autoscale = { min = 1, max = 3, cpu = 70 }
    }
    cleanup = {
      command   = ["blinder", "cleanup", "--loop"]
      cpu       = 512
      memory    = 1024
      desired   = 1
      port      = null
      spot      = true
      role      = "cleanup"
      single    = true
      autoscale = null
    }
  }

  # Environment shared by every Python service (names read by blinder/config.py).
  server_environment = [for k, v in {
    BLINDER_MODE                          = "full"
    LOG_LEVEL                             = "INFO"
    DB_HOST                               = aws_db_instance.main.address
    DB_PORT                               = tostring(aws_db_instance.main.port)
    DB_NAME                               = "blinder"
    DB_USER                               = "blinder"
    DB_SSL                                = "require"
    QDRANT_URL                            = "http://qdrant.${local.namespace}:6333"
    S3_CREDENTIALS                        = "iam" # the task role, never a stored key
    S3_ENDPOINT                           = "https://s3.${var.region}.amazonaws.com"
    S3_REGION                             = var.region
    S3_BUCKET                             = aws_s3_bucket.frames.bucket
    KAFKA_BOOTSTRAP                       = aws_msk_cluster.main.bootstrap_brokers_tls
    KAFKA_SECURITY_PROTOCOL               = "SSL"
    KAFKA_REPLICATION_FACTOR              = "2"
    LIVEKIT_URL                           = local.livekit_url
    LIVEKIT_PUBLIC_URL                    = local.livekit_url
    APPLE_AUDIENCE                        = var.apple_audience
    COOKIE_SECURE                         = "true"
    DASHBOARD_ORIGINS                     = local.app_url
    PUBLIC_HOST                           = local.app_domain
    HF_HUB_OFFLINE                        = "1" # the weights are baked into the image
    TRANSFORMERS_OFFLINE                  = "1"
    PADDLE_PDX_DISABLE_MODEL_SOURCE_CHECK = "True"
    BLINDER_MODELS_DIR                    = "/models"
    HF_HOME                               = "/models/hf"
    YOLO_CONFIG_DIR                       = "/models/ultralytics"
    PADDLE_PDX_CACHE_HOME                 = "/models/paddlex"
  } : { name = k, value = v }]

  # Secrets are injected by ECS at start from Secrets Manager; they never appear in the task definition.
  server_secrets = concat(
    [{ name = "DB_PASSWORD", valueFrom = "${local.rds_secret_arn}:password::" }],
    [for k in local.app_secret_keys : { name = k, valueFrom = "${aws_secretsmanager_secret.app.arn}:${k}::" }],
  )

  log_options = { for s in concat(keys(local.server_services), ["dashboard", "qdrant"]) : s => {
    awslogs-group         = aws_cloudwatch_log_group.service[s].name
    awslogs-region        = var.region
    awslogs-stream-prefix = s
  } }
}

# ------------------------------------------------------------------ cluster
resource "aws_ecs_cluster" "main" {
  name = var.name

  setting {
    name  = "containerInsights"
    value = var.container_insights ? "enabled" : "disabled"
  }

  service_connect_defaults {
    namespace = aws_service_discovery_http_namespace.main.arn
  }
}

resource "aws_ecs_cluster_capacity_providers" "main" {
  cluster_name       = aws_ecs_cluster.main.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }
}

# Service Connect: tasks reach Qdrant as http://qdrant.blinder.local:6333.
resource "aws_service_discovery_http_namespace" "main" {
  name        = local.namespace
  description = "Blinder internal services (ECS Service Connect)"
}

resource "aws_cloudwatch_log_group" "service" {
  for_each          = toset(concat(keys(local.server_services), ["dashboard", "qdrant"]))
  name              = "/${var.name}/${each.key}"
  retention_in_days = var.log_retention_days
}

# ------------------------------------------------------------------ IAM
data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    # Only ECS tasks of this account may use these roles (confused-deputy protection).
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account]
    }
  }
}

# Execution role: what ECS itself needs to start a task (pull the image, write logs, read secrets).
resource "aws_iam_role" "execution" {
  name               = "${var.name}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_secrets" {
  statement {
    sid       = "ReadTheTwoSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.app.arn, local.rds_secret_arn]
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  name   = "read-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_secrets.json
}

# Task roles: what the code inside may do. Least privilege on the frames bucket, per service.
locals {
  task_roles = {
    api     = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"] # images, account deletion
    ingest  = ["s3:PutObject", "s3:DeleteObject"]                 # stores frames
    worker  = ["s3:GetObject"]                                    # reads frames
    cleanup = ["s3:DeleteObject"]                                 # the 10-minute retention job
    basic   = []                                                  # dashboard, Qdrant: no AWS access
  }
}

resource "aws_iam_role" "task" {
  for_each           = local.task_roles
  name               = "${var.name}-task-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "task" {
  for_each = local.task_roles

  dynamic "statement" {
    for_each = length(each.value) > 0 ? [1] : []
    content {
      sid       = "FrameImages"
      actions   = each.value
      resources = ["${aws_s3_bucket.frames.arn}/*"]
    }
  }

  dynamic "statement" {
    for_each = length(each.value) > 0 ? [1] : []
    content {
      sid       = "FrameBucket" # HeadBucket at start, listing a prefix when an account is deleted
      actions   = ["s3:ListBucket"]
      resources = [aws_s3_bucket.frames.arn]
    }
  }

  statement {
    sid = "EcsExec" # `aws ecs execute-command` for debugging, instead of SSH
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "task" {
  for_each = local.task_roles
  name     = "blinder-${each.key}"
  role     = aws_iam_role.task[each.key].id
  policy   = data.aws_iam_policy_document.task[each.key].json
}

# ------------------------------------------------------------------ task definitions
resource "aws_ecs_task_definition" "server" {
  for_each = local.server_services

  family                   = "${var.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = each.value.cpu
  memory                   = each.value.memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task[each.value.role].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64" # PaddleOCR has no Linux ARM build
  }

  ephemeral_storage {
    size_in_gib = 30 # the server image (PyTorch, PaddleOCR, model weights) unpacks to several GB
  }

  container_definitions = jsonencode([merge(
    {
      name             = each.key
      image            = local.server_image
      essential        = true
      command          = each.value.command
      environment      = local.server_environment
      secrets          = local.server_secrets
      stopTimeout      = 30
      linuxParameters  = { initProcessEnabled = true } # needed by ECS Exec
      logConfiguration = { logDriver = "awslogs", options = local.log_options[each.key] }
      portMappings = each.value.port == null ? [] : [{
        name          = each.key
        containerPort = each.value.port
        protocol      = "tcp"
        appProtocol   = "http"
      }]
    },
    each.key != "api" ? {} : {
      healthCheck = {
        command     = ["CMD-SHELL", "curl -fsS http://localhost:8000/healthz || exit 1"]
        interval    = 15
        timeout     = 5
        retries     = 3
        startPeriod = 120
      }
    },
  )])
}

resource "aws_ecs_task_definition" "dashboard" {
  family                   = "${var.name}-dashboard"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task["basic"].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "dashboard"
    image     = local.dashboard_image
    essential = true
    environment = [
      { name = "BLINDER_API_URL", value = local.app_url }, # same origin as the dashboard: no CORS
      { name = "PORT", value = "3000" },
      { name = "HOSTNAME", value = "0.0.0.0" },
    ]
    portMappings     = [{ name = "dashboard", containerPort = 3000, protocol = "tcp", appProtocol = "http" }]
    logConfiguration = { logDriver = "awslogs", options = local.log_options["dashboard"] }
    linuxParameters  = { initProcessEnabled = true }
  }])
}

resource "aws_ecs_task_definition" "qdrant" {
  family                   = "${var.name}-qdrant"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task["basic"].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "qdrant"
    image     = var.qdrant_image
    essential = true
    environment = [
      { name = "QDRANT__TELEMETRY_DISABLED", value = "true" },
    ]
    portMappings     = [{ name = "qdrant", containerPort = 6333, protocol = "tcp", appProtocol = "http" }]
    ulimits          = [{ name = "nofile", softLimit = 65536, hardLimit = 65536 }]
    logConfiguration = { logDriver = "awslogs", options = local.log_options["qdrant"] }
  }])
}

# ------------------------------------------------------------------ services
locals {
  scaled_services = { for k, v in local.server_services : k => v if v.autoscale != null }
  fixed_services  = { for k, v in local.server_services : k => v if v.autoscale == null }
}

# Services whose size autoscaling manages (api, OCR and embedding workers).
resource "aws_ecs_service" "scaled" {
  for_each = local.scaled_services

  name                   = each.key
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.server[each.key].arn
  desired_count          = var.paused ? 0 : each.value.autoscale.min # only at creation; autoscaling owns it after
  enable_execute_command = true
  propagate_tags         = "SERVICE"

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = each.value.port == null ? null : 180

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  capacity_provider_strategy {
    capacity_provider = each.value.spot && var.workers_on_spot ? "FARGATE_SPOT" : "FARGATE"
    weight            = 1
  }

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = false
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.main.arn
  }

  dynamic "load_balancer" {
    for_each = each.key == "api" ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.api.arn
      container_name   = "api"
      container_port   = 8000
    }
  }

  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [aws_ecs_cluster_capacity_providers.main, aws_lb_listener.http, aws_ecs_service.qdrant]
}

# Services with a fixed size (ingest and cleanup run exactly once, the object worker once).
resource "aws_ecs_service" "fixed" {
  for_each = local.fixed_services

  name                   = each.key
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.server[each.key].arn
  desired_count          = var.paused ? 0 : each.value.desired
  enable_execute_command = true
  propagate_tags         = "SERVICE"

  # "single" services stop the old task before starting the new one: never two at once.
  deployment_minimum_healthy_percent = each.value.single ? 0 : 100
  deployment_maximum_percent         = each.value.single ? 100 : 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  capacity_provider_strategy {
    capacity_provider = each.value.spot && var.workers_on_spot ? "FARGATE_SPOT" : "FARGATE"
    weight            = 1
  }

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = false
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.main.arn
  }

  depends_on = [aws_ecs_cluster_capacity_providers.main, aws_ecs_service.qdrant]
}

resource "aws_ecs_service" "dashboard" {
  name                   = "dashboard"
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.dashboard.arn
  desired_count          = var.paused ? 0 : 1
  enable_execute_command = true
  propagate_tags         = "SERVICE"

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = 60

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.dashboard.arn
    container_name   = "dashboard"
    container_port   = 3000
  }

  depends_on = [aws_ecs_cluster_capacity_providers.main, aws_lb_listener.http]
}

# Qdrant: exactly one task (two would split the vectors between them), reached via Service Connect.
resource "aws_ecs_service" "qdrant" {
  name                   = "qdrant"
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.qdrant.arn
  desired_count          = var.paused ? 0 : 1
  enable_execute_command = true
  propagate_tags         = "SERVICE"

  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100

  capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = false
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.main.arn

    service {
      port_name      = "qdrant"
      discovery_name = "qdrant"
      client_alias {
        port     = 6333
        dns_name = "qdrant.${local.namespace}"
      }
    }
  }

  depends_on = [aws_ecs_cluster_capacity_providers.main]
}

# ------------------------------------------------------------------ autoscaling (CPU target tracking)
resource "aws_appautoscaling_target" "scaled" {
  for_each = local.scaled_services

  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.scaled[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.paused ? 0 : each.value.autoscale.min # paused: autoscaling takes it to 0
  max_capacity       = var.paused ? 0 : each.value.autoscale.max
}

resource "aws_appautoscaling_policy" "cpu" {
  for_each = local.scaled_services

  name               = "${each.key}-cpu-${each.value.autoscale.cpu}"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.scaled[each.key].service_namespace
  resource_id        = aws_appautoscaling_target.scaled[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.scaled[each.key].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = each.value.autoscale.cpu
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}
