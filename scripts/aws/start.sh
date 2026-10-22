#!/usr/bin/env bash
# Resume after `make aws-stop`: start the database, then the containers and the LiveKit host.
#
#   scripts/aws/start.sh                (or: make aws-start)
source "$(dirname "$0")/common.sh"
need_aws
tf_init

DB="$(tf_output db_instance_identifier)"
STATE="$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].DBInstanceStatus' --output text)"
if [ "$STATE" = stopped ]; then
  say "starting the database ($DB), a few minutes"
  aws rds start-db-instance --db-instance-identifier "$DB" >/dev/null
fi
aws rds wait db-instance-available --db-instance-identifier "$DB"

set_tfvar paused false
say "starting the services and the LiveKit host"
tf apply -input=false -auto-approve >/dev/null

CLUSTER="$(tf_output cluster_name)"
aws ecs wait services-stable --cluster "$CLUSTER" --services api dashboard ||
  die "not stable yet - check the ECS console"
say "running again: $(tf_output app_url)"
