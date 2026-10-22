#!/usr/bin/env bash
# Pause Blinder between demos: every ECS service to 0 tasks, the LiveKit host off, the database
# stopped. Frames in S3 and Qdrant are gone within the hour anyway (10-minute retention).
#
# STILL BILLED while paused (they cannot be stopped): Amazon MSK (~$80/month), the NAT gateway
# (~$38), the load balancer (~$20), two public IPv4 addresses (~$7), database storage, images and
# secrets (~$10) - about $155/month. `make aws-destroy` removes everything.
# AWS restarts a stopped database by itself after 7 days; run this again to stop it.
#
#   scripts/aws/stop.sh                 (or: make aws-stop)
source "$(dirname "$0")/common.sh"
need_aws
tf_init

set_tfvar paused true
say "scaling every service to 0 and turning the LiveKit host off"
tf apply -input=false -auto-approve >/dev/null

DB="$(tf_output db_instance_identifier)"
STATE="$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].DBInstanceStatus' --output text)"
if [ "$STATE" = available ]; then
  aws rds stop-db-instance --db-instance-identifier "$DB" >/dev/null
  say "stopping the database ($DB)"
else
  say "database is '$STATE', not stopping it"
fi

cat <<'EOF'
==> paused. Still billed: MSK, NAT gateway, load balancer, public IPs, storage (about $155/month).
    Resume with: make aws-start
EOF
