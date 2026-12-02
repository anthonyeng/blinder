# The managed data stores: RDS PostgreSQL, Amazon MSK (Kafka) and the S3 bucket for frame images.
# Qdrant runs as an ECS service instead (ecs.tf): its data only lives 10 minutes.

# ------------------------------------------------------------------ PostgreSQL (RDS)
resource "aws_db_subnet_group" "main" {
  name       = var.name
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_parameter_group" "postgres" {
  name   = "${var.name}-postgres17"
  family = "postgres17"

  parameter {
    name  = "rds.force_ssl" # the app connects with DB_SSL=require
    value = "1"
  }
}

resource "random_id" "final_snapshot" {
  byte_length = 3
}

resource "aws_db_instance" "main" {
  identifier     = var.name
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  # Never the paid "extended support" after a major version's end of life.
  engine_lifecycle_support = "open-source-rds-extended-support-disabled"

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_allocated_storage * 5
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name  = "blinder"
  username = "blinder"
  # RDS makes the password and keeps it in its own Secrets Manager secret (rotated by AWS);
  # the ECS tasks read it from there as DB_PASSWORD. It never appears in Terraform state.
  manage_master_user_password = true

  multi_az               = var.db_multi_az
  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.postgres.name

  backup_retention_period    = var.db_backup_retention_days
  delete_automated_backups   = true
  copy_tags_to_snapshot      = true
  deletion_protection        = var.db_deletion_protection
  skip_final_snapshot        = var.db_skip_final_snapshot
  final_snapshot_identifier  = "${var.name}-final-${random_id.final_snapshot.hex}"
  auto_minor_version_upgrade = true
  apply_immediately          = false

  # Free tier of Performance Insights (7 days): which queries are slow, if the API ever is.
  performance_insights_enabled          = true
  performance_insights_retention_period = 7
}

# ------------------------------------------------------------------ Kafka (Amazon MSK)
resource "aws_msk_configuration" "main" {
  name           = "${var.name}-kafka"
  kafka_versions = [var.msk_kafka_version]

  # The app creates its own topics and sets retention.ms = RETENTION_SECONDS (10 minutes) and
  # segment.ms = 1 minute on each (server/blinder/bus/kafka.py): messages name people's frames and
  # detections. The broker defaults below say the same, for any topic made another way.
  server_properties = <<-PROPERTIES
    auto.create.topics.enable=false
    default.replication.factor=2
    min.insync.replicas=1
    num.partitions=3
    log.retention.ms=600000
    log.roll.ms=60000
  PROPERTIES
}

resource "aws_cloudwatch_log_group" "msk" {
  name              = "/${var.name}/msk"
  retention_in_days = var.log_retention_days
}

resource "aws_msk_cluster" "main" {
  cluster_name           = var.name
  kafka_version          = var.msk_kafka_version
  number_of_broker_nodes = length(local.azs) # one broker per availability zone

  broker_node_group_info {
    instance_type   = var.msk_instance_type
    client_subnets  = aws_subnet.private[*].id
    security_groups = [aws_security_group.kafka.id]

    storage_info {
      ebs_storage_info {
        volume_size = var.msk_volume_size
      }
    }
  }

  # TLS between the app and the brokers and between brokers. No client login: only the ECS tasks'
  # security group can reach port 9094 (future hardening: IAM authentication on port 9098).
  encryption_info {
    encryption_in_transit {
      client_broker = "TLS"
      in_cluster    = true
    }
  }

  client_authentication {
    unauthenticated = true
  }

  configuration_info {
    arn      = aws_msk_configuration.main.arn
    revision = aws_msk_configuration.main.latest_revision
  }

  logging_info {
    broker_logs {
      cloudwatch_logs {
        enabled   = true
        log_group = aws_cloudwatch_log_group.msk.name
      }
    }
  }
}

# ------------------------------------------------------------------ frame images (S3)
# Private, encrypted, unversioned (a delete is a real delete), and anything older than one day
# expires: a safety net behind the app's own 10-minute retention job (hard rule 5).
resource "aws_s3_bucket" "frames" {
  bucket        = "${var.name}-frames-${local.account}-${var.region}"
  force_destroy = true # it only ever holds frames from the last few minutes
}

resource "aws_s3_bucket_public_access_block" "frames" {
  bucket                  = aws_s3_bucket.frames.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "frames" {
  bucket = aws_s3_bucket.frames.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "frames" {
  bucket = aws_s3_bucket.frames.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "frames" {
  bucket = aws_s3_bucket.frames.id

  rule {
    id     = "expire-frames-after-one-day"
    status = "Enabled"
    filter {}

    expiration {
      days = 1
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_s3_bucket_policy" "frames" {
  bucket = aws_s3_bucket.frames.id
  policy = data.aws_iam_policy_document.tls_only["frames"].json

  depends_on = [aws_s3_bucket_public_access_block.frames]
}

# "Deny anything that is not HTTPS", for every bucket we own.
data "aws_iam_policy_document" "tls_only" {
  for_each = {
    frames = aws_s3_bucket.frames.arn
    build  = aws_s3_bucket.build.arn
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [each.value, "${each.value}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}
