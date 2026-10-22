# Secrets Manager. Terraform only creates the containers; scripts/aws/secrets.sh puts the values
# in, so no key ever lands in Terraform state or in git (hard rule 8: keys only on the server).
#
#   <name>/app      JSON: ANTHROPIC_API_KEY, ELEVENLABS_API_KEY, DASHBOARD_PASSWORD,
#                         SESSION_SECRET, LIVEKIT_API_KEY, LIVEKIT_API_SECRET   (read by the ECS tasks)
#   <name>/livekit  JSON: LIVEKIT_API_KEY, LIVEKIT_API_SECRET                    (read by the LiveKit host)
#
# The LiveKit host gets its own small secret so it never sees the Anthropic or ElevenLabs keys.
# The database password is a third secret, made and rotated by RDS itself (data.tf).

resource "aws_secretsmanager_secret" "app" {
  name                    = "${var.name}/app"
  description             = "Blinder server secrets (values written by scripts/aws/secrets.sh, never by Terraform)"
  recovery_window_in_days = var.secret_recovery_days
}

resource "aws_secretsmanager_secret" "livekit" {
  name                    = "${var.name}/livekit"
  description             = "LiveKit API key and secret for the LiveKit host (written by scripts/aws/secrets.sh)"
  recovery_window_in_days = var.secret_recovery_days
}

locals {
  # ECS reads single JSON keys from a secret: "<secret arn>:<json key>::"
  app_secret_keys = [
    "ANTHROPIC_API_KEY",
    "ELEVENLABS_API_KEY",
    "DASHBOARD_PASSWORD",
    "SESSION_SECRET",
    "LIVEKIT_API_KEY",
    "LIVEKIT_API_SECRET",
  ]
  rds_secret_arn = aws_db_instance.main.master_user_secret[0].secret_arn
}
