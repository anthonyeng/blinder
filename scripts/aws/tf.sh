#!/usr/bin/env bash
# Run OpenTofu on the main stack with the right state, profile and region.
#
#   scripts/aws/tf.sh plan | apply | output | <any tofu command>
#   (make aws-plan, make aws-apply, make aws-outputs)
source "$(dirname "$0")/common.sh"
need_aws
tf_init

case "${1:-plan}" in
  plan) tf plan -input=false ;;
  apply)
    tf apply "${@:2}" # asks for approval (type "yes")
    say "app:     $(tf_output app_url)"
    say "LiveKit: $(tf_output livekit_url)"
    ;;
  output) (cd "$TF_DIR" && "$TOFU" output) ;;
  *) (cd "$TF_DIR" && "$TOFU" "$@") ;;
esac
