#!/usr/bin/env bash
# Shared settings for scripts/aws/*.sh (sourced, not run). bash 3.2 compatible (macOS).
#
#   AWS_PROFILE  which AWS CLI profile to use      (default: blinder; create it with `aws configure --profile blinder`)
#   AWS_REGION   where Blinder runs                (default: eu-central-1, Frankfurt)
#   TOFU         the OpenTofu/Terraform binary     (default: tofu)

set -euo pipefail

# shellcheck disable=SC2034 # these are used by the scripts that source this file
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TF_DIR="$ROOT/infra/aws"
# shellcheck disable=SC2034
BOOTSTRAP_DIR="$TF_DIR/bootstrap"
DEPLOY_VARS="$TF_DIR/deploy.auto.tfvars" # image_tag and paused, kept between runs (gitignored)
# shellcheck disable=SC2034
LAST_BUILD="$ROOT/.run/aws-last-build"    # tag of the newest image built by build.sh

export AWS_PROFILE="${AWS_PROFILE:-blinder}"
export AWS_REGION="${AWS_REGION:-eu-central-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
export AWS_PAGER=""
export TF_IN_AUTOMATION=1
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-$HOME/.cache/opentofu-plugins}"
mkdir -p "$TF_PLUGIN_CACHE_DIR"
TOFU="${TOFU:-tofu}"

die() {
  echo "error: $*" >&2
  exit 1
}

say() {
  echo "==> $*"
}

command -v aws >/dev/null || die "the AWS CLI is required: brew install awscli"
command -v "$TOFU" >/dev/null || die "OpenTofu is required: brew install opentofu"

# Fail early, with the fix, when there are no working credentials.
need_aws() {
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)" ||
    die "no working AWS credentials for profile '$AWS_PROFILE'. Run: aws configure --profile $AWS_PROFILE"
  export ACCOUNT_ID
}

# `tofu init` against the S3 state bucket (backend.hcl is written by bootstrap.sh).
tf_init() {
  [ -f "$TF_DIR/backend.hcl" ] || die "no infra/aws/backend.hcl yet. Run: make aws-bootstrap"
  (cd "$TF_DIR" && "$TOFU" init -input=false -backend-config=backend.hcl >/dev/null)
}

tf() {
  (cd "$TF_DIR" && "$TOFU" "$@" -var "region=$AWS_REGION")
}

tf_output() {
  (cd "$TF_DIR" && "$TOFU" output -raw "$1")
}

# Set `key = value` in deploy.auto.tfvars (OpenTofu loads *.auto.tfvars by itself).
set_tfvar() {
  local key="$1" value="$2" tmp
  tmp="$(mktemp)"
  if [ -f "$DEPLOY_VARS" ]; then
    grep -v "^${key}[[:space:]]*=" "$DEPLOY_VARS" >"$tmp" || true
  else
    echo "# Written by scripts/aws/*.sh - which images run, and whether the stack is paused." >"$tmp"
  fi
  echo "$key = $value" >>"$tmp"
  mv "$tmp" "$DEPLOY_VARS"
}

# Read a key from deploy.auto.tfvars (empty when unset).
get_tfvar() {
  [ -f "$DEPLOY_VARS" ] || return 0
  sed -n "s/^${1}[[:space:]]*=[[:space:]]*//p" "$DEPLOY_VARS" | tr -d '"' | tail -1
}

server_services() {
  echo "api ingest worker-ocr worker-objects worker-embed cleanup dashboard"
}
