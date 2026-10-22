#!/usr/bin/env bash
# Once per AWS account + region: create the S3 bucket that holds the OpenTofu state, and write
# infra/aws/backend.hcl so the main stack keeps its state there (with S3 native locking).
# Also starts deploy.auto.tfvars with paused = true: the first `make aws-apply` builds the
# infrastructure without starting any container (there are no images or secrets yet).
#
#   scripts/aws/bootstrap.sh            (or: make aws-bootstrap)
source "$(dirname "$0")/common.sh"
need_aws

say "state bucket in account $ACCOUNT_ID, region $AWS_REGION"
(cd "$BOOTSTRAP_DIR" && "$TOFU" init -input=false >/dev/null)
(cd "$BOOTSTRAP_DIR" && "$TOFU" apply -input=false -auto-approve -var "region=$AWS_REGION")
BUCKET="$(cd "$BOOTSTRAP_DIR" && "$TOFU" output -raw state_bucket)"

cat >"$TF_DIR/backend.hcl" <<EOF
# Written by scripts/aws/bootstrap.sh (gitignored): where the main stack keeps its state.
bucket       = "$BUCKET"
key          = "blinder/main.tfstate"
region       = "$AWS_REGION"
encrypt      = true
use_lockfile = true
EOF

if [ -z "$(get_tfvar paused)" ]; then
  set_tfvar paused true
  set_tfvar image_tag '"latest"'
fi

tf_init
say "ready. Next: make aws-apply   (about 30-40 minutes the first time: MSK and RDS are slow to create)"
