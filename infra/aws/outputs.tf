output "app_url" {
  description = "Dashboard and API (HTTPS). The iPhone's server address: Settings > Advanced > Server address."
  value       = local.app_url
}

output "livekit_url" {
  description = "Live video (secure WebSocket) - the API hands it to phones and dashboards."
  value       = local.livekit_url
}

output "region" {
  value = var.region
}

output "ecr_server_repository_url" {
  value = aws_ecr_repository.repo["server"].repository_url
}

output "ecr_dashboard_repository_url" {
  value = aws_ecr_repository.repo["dashboard"].repository_url
}

output "cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "services" {
  description = "ECS services in the cluster."
  value       = concat(sort(keys(local.server_services)), ["dashboard", "qdrant"])
}

output "build_project_name" {
  value = aws_codebuild_project.images.name
}

output "build_bucket" {
  value = aws_s3_bucket.build.bucket
}

output "frames_bucket" {
  value = aws_s3_bucket.frames.bucket
}

output "app_secret_arn" {
  description = "Secrets Manager secret with the server's keys (filled by scripts/aws/secrets.sh)."
  value       = aws_secretsmanager_secret.app.arn
}

output "app_secret_name" {
  value = aws_secretsmanager_secret.app.name
}

output "livekit_secret_name" {
  value = aws_secretsmanager_secret.livekit.name
}

output "db_instance_identifier" {
  value = aws_db_instance.main.identifier
}

output "livekit_asg_name" {
  value = aws_autoscaling_group.livekit.name
}

output "image_tag" {
  description = "The image tag the services run."
  value       = var.image_tag
}

output "paused" {
  value = var.paused
}
