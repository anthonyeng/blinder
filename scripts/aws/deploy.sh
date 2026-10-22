#!/usr/bin/env bash
# Run a built image tag: point every task definition at it, unpause, apply, restart the services
# (so they also re-read Secrets Manager), and wait until the API answers.
#
#   scripts/aws/deploy.sh [tag]         (or: make aws-deploy, make aws-deploy TAG=<sha>)
#   AUTO_APPROVE=1 skips the "apply these changes?" question.
source "$(dirname "$0")/common.sh"
need_aws
tf_init

TAG="${1:-}"
[ -n "$TAG" ] || TAG="$(cat "$LAST_BUILD" 2>/dev/null || true)"
[ -n "$TAG" ] || die "no image tag: run make aws-build first, or pass TAG=<sha>"

for repo in "$(tf_output ecr_server_repository_url)" "$(tf_output ecr_dashboard_repository_url)"; do
  aws ecr describe-images --repository-name "${repo#*/}" --image-ids "imageTag=$TAG" >/dev/null 2>&1 ||
    die "image ${repo#*/}:$TAG is not in ECR (run make aws-build)"
done

say "deploying images $TAG"
set_tfvar image_tag "\"$TAG\""
set_tfvar paused false
if [ "${AUTO_APPROVE:-0}" = 1 ]; then
  tf apply -input=false -auto-approve
else
  tf apply # shows the changes and asks for "yes"
fi

CLUSTER="$(tf_output cluster_name)"
SERVICES="$(server_services)"
say "restarting the services (new image, current secrets)"
for service in $SERVICES; do
  aws ecs update-service --cluster "$CLUSTER" --service "$service" --force-new-deployment >/dev/null
done

say "waiting for the API and dashboard to be stable (up to 10 minutes)"
aws ecs wait services-stable --cluster "$CLUSTER" --services api dashboard ||
  die "not stable yet - check: aws ecs describe-services --cluster $CLUSTER --services api dashboard"

APP_URL="$(tf_output app_url)"
for _ in $(seq 1 30); do
  curl -fsS "$APP_URL/healthz" >/dev/null 2>&1 && break
  sleep 10
done
curl -fsS "$APP_URL/readyz" || true
echo

cat <<EOF
==> Blinder is running.
    Dashboard and API : $APP_URL   (dashboard password: see 'make aws-secrets')
    Live video        : $(tf_output livekit_url)
    iPhone            : Settings > Advanced > Server address = $APP_URL, then sign in again
    Pause when idle   : make aws-stop
EOF
