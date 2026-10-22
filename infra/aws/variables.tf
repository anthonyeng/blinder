# Everything you might want to change. Persistent choices go in terraform.tfvars (gitignored,
# see terraform.tfvars.example); the deploy scripts keep image_tag and paused in deploy.auto.tfvars.

variable "region" {
  description = "AWS region. Frankfurt is the closest full-service region to Lebanon."
  type        = string
  default     = "eu-central-1"
}

variable "name" {
  description = "Prefix for every resource name (and the Project tag)."
  type        = string
  default     = "blinder"
}

# ------------------------------------------------------------------ deploy state (set by scripts)
variable "image_tag" {
  description = "Tag of the blinder-server and blinder-dashboard images to run (the short commit SHA from `make aws-build`)."
  type        = string
  default     = "latest"
}

variable "paused" {
  description = "true = every ECS service at 0 tasks and the LiveKit host off (make aws-stop). The database is stopped by the script."
  type        = bool
  default     = false
}

# ------------------------------------------------------------------ network
variable "vpc_cidr" {
  description = "Address range of the VPC."
  type        = string
  default     = "10.40.0.0/16"
}

variable "single_nat_gateway" {
  description = "true = one NAT gateway (cheaper); false = one per availability zone (survives a zone outage)."
  type        = bool
  default     = true
}

# ------------------------------------------------------------------ database
variable "db_instance_class" {
  description = "RDS PostgreSQL instance size."
  type        = string
  default     = "db.t4g.small"
}

variable "db_engine_version" {
  description = "PostgreSQL version. A major version (\"17\") lets RDS pick the newest 17.x and apply minor upgrades."
  type        = string
  default     = "17"
}

variable "db_multi_az" {
  description = "A standby copy of the database in a second availability zone (automatic failover)."
  type        = bool
  default     = true
}

variable "db_allocated_storage" {
  description = "Database disk in GB (grows automatically up to 5x when needed)."
  type        = number
  default     = 20
}

variable "db_backup_retention_days" {
  description = "Days of automated backups. Backups may hold up to this many days of frame rows (OCR text, objects; never images), see README privacy notes. 0 turns backups off."
  type        = number
  default     = 1
}

variable "db_deletion_protection" {
  description = "Block deleting the database by accident. scripts/aws/destroy.sh turns it off first."
  type        = bool
  default     = true
}

variable "db_skip_final_snapshot" {
  description = "On destroy: false = keep one final snapshot of the database, true = delete everything."
  type        = bool
  default     = false
}

# ------------------------------------------------------------------ Kafka (MSK)
variable "msk_instance_type" {
  description = "Broker size of the Amazon MSK cluster (2 brokers)."
  type        = string
  default     = "kafka.t3.small"
}

variable "msk_kafka_version" {
  description = "Apache Kafka version on MSK."
  type        = string
  default     = "3.8.x"
}

variable "msk_volume_size" {
  description = "Disk per broker in GB. Messages are tiny (frame ids), and frames expire after 10 minutes."
  type        = number
  default     = 10
}

# ------------------------------------------------------------------ containers
variable "container_insights" {
  description = "ECS Container Insights (per-service CPU/memory/task-count metrics; needed by the running-task alarms)."
  type        = bool
  default     = true
}

variable "workers_on_spot" {
  description = "Run the OCR/object/embedding workers and the cleanup job on Fargate Spot (about 70% cheaper; a reclaimed task is replaced and its Kafka consumer group picks up where it left off)."
  type        = bool
  default     = true
}

variable "qdrant_image" {
  description = "Qdrant container image. Its data is deliberately ephemeral: frames only live 10 minutes."
  type        = string
  default     = "qdrant/qdrant:v1.19.2"
}

variable "apple_audience" {
  description = "Sign in with Apple: the iPhone app's bundle ID(s), comma-separated."
  type        = string
  default     = "com.onecallproduction.blinder"
}

variable "log_retention_days" {
  description = "How long CloudWatch keeps the services' logs."
  type        = number
  default     = 14
}

variable "secret_recovery_days" {
  description = "Days a deleted secret can still be restored. 0 deletes at once, so a destroyed stack can be recreated right away (scripts/aws/secrets.sh refills the values)."
  type        = number
  default     = 0
}

# ------------------------------------------------------------------ live video (LiveKit on EC2)
variable "livekit_instance_type" {
  description = "EC2 size of the self-hosted LiveKit server."
  type        = string
  default     = "t3.medium"
}

variable "livekit_image" {
  description = "LiveKit server container image."
  type        = string
  default     = "livekit/livekit-server:v1.13.10"
}

variable "caddy_image" {
  description = "Caddy container image (HTTPS certificate for the LiveKit address)."
  type        = string
  default     = "caddy:2.10"
}

# ------------------------------------------------------------------ edge and monitoring
variable "enable_waf" {
  description = "Put an AWS WAF web ACL with a per-IP rate limit in front of CloudFront (about $6/month plus requests)."
  type        = bool
  default     = false
}

variable "waf_rate_limit" {
  description = "WAF: maximum requests per IP in any 5-minute window before it is blocked."
  type        = number
  default     = 2000
}

variable "alert_email" {
  description = "Email for alarms and budget alerts (AWS sends a confirmation link first). Empty = no email."
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  description = "Monthly AWS cost budget; alerts at 80% and 100%."
  type        = number
  default     = 700
}

variable "codebuild_image" {
  description = "CodeBuild image used to build the containers (x86_64, Amazon Linux 2023)."
  type        = string
  default     = "aws/codebuild/amazonlinux-x86_64-standard:5.0"
}
