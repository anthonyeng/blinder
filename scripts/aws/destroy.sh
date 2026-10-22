#!/usr/bin/env bash
# Delete the whole Blinder stack from AWS. Asks you to type the region first.
# Accounts, questions and frames are deleted with the database (unless you keep a final snapshot).
# The state bucket (made by bootstrap.sh) is kept; how to remove it is printed at the end.
#
#   scripts/aws/destroy.sh              (or: make aws-destroy)
source "$(dirname "$0")/common.sh"
need_aws
tf_init

cat <<EOF
This deletes EVERYTHING Blinder runs in AWS account $ACCOUNT_ID, region $AWS_REGION:
the containers, the LiveKit host, the database (accounts, questions), Kafka, the buckets,
the images and the secrets. It cannot be undone.
EOF
printf 'Type the region (%s) to continue: ' "$AWS_REGION"
read -r ANSWER
[ "$ANSWER" = "$AWS_REGION" ] || die "cancelled"

printf 'Keep one final snapshot of the database (accounts, question history)? [y/N] '
read -r KEEP
if [ "$KEEP" = y ] || [ "$KEEP" = Y ]; then
  SKIP=false
else
  SKIP=true
fi

say "turning off the database's deletion protection"
tf apply -input=false -auto-approve \
  -var "db_deletion_protection=false" -var "db_skip_final_snapshot=$SKIP" >/dev/null

say "destroying (about 20 minutes: MSK and CloudFront are slow to delete)"
tf destroy -input=false -auto-approve \
  -var "db_deletion_protection=false" -var "db_skip_final_snapshot=$SKIP"

rm -f "$DEPLOY_VARS"
BUCKET="$(cd "$BOOTSTRAP_DIR" && "$TOFU" output -raw state_bucket 2>/dev/null || echo "<state bucket>")"
cat <<EOF
==> destroyed. Left on purpose: the state bucket $BUCKET (state history).
    To remove it too: empty it in the S3 console (the "Empty" button also removes old versions),
    then: cd infra/aws/bootstrap && tofu destroy -var region=$AWS_REGION
EOF
