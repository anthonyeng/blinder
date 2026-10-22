#!/usr/bin/env bash
# Build both images in the cloud (CodeBuild, x86_64) from the COMMITTED code and push them to ECR.
# Only what is in git ships: commit first. --dirty also ships uncommitted changes to tracked files.
# The image tag is the short commit SHA (with -dirty), saved for `make aws-deploy`.
#
#   scripts/aws/build.sh [--dirty]      (or: make aws-build, make aws-build DIRTY=1)
source "$(dirname "$0")/common.sh"
need_aws
tf_init

DIRTY=0
[ "${1:-}" = "--dirty" ] && DIRTY=1
cd "$ROOT"

if [ "$DIRTY" = 1 ]; then
  REF="$(git stash create)" # a commit object with the working-tree changes, nothing is stashed
  [ -n "$REF" ] || REF=HEAD
  TAG="$(git rev-parse --short=12 HEAD)-dirty"
else
  if ! git diff --quiet || ! git diff --cached --quiet; then
    die "uncommitted changes: commit them first (only committed code ships), or use --dirty"
  fi
  REF=HEAD
  TAG="$(git rev-parse --short=12 HEAD)"
fi

BUCKET="$(tf_output build_bucket)"
PROJECT="$(tf_output build_project_name)"
mkdir -p "$TF_DIR/.build" "$(dirname "$LAST_BUILD")"
ZIP="$TF_DIR/.build/source-$TAG.zip"

say "packing $REF as $TAG"
git archive --format=zip -o "$ZIP" "$REF"
aws s3 cp --only-show-errors "$ZIP" "s3://$BUCKET/source/$TAG.zip"

say "building in CodeBuild ($PROJECT), usually 15-25 minutes"
BUILD_ID="$(aws codebuild start-build --project-name "$PROJECT" \
  --source-location-override "$BUCKET/source/$TAG.zip" \
  --environment-variables-override "name=IMAGE_TAG,value=$TAG,type=PLAINTEXT" \
  --query build.id --output text)"
echo "    console: https://$AWS_REGION.console.aws.amazon.com/codesuite/codebuild/projects/$PROJECT/build/$BUILD_ID/?region=$AWS_REGION"

STATUS=IN_PROGRESS
LAST_PHASE=""
while [ "$STATUS" = IN_PROGRESS ]; do
  sleep 20
  read -r STATUS PHASE <<<"$(aws codebuild batch-get-builds --ids "$BUILD_ID" \
    --query 'builds[0].[buildStatus,currentPhase]' --output text)"
  if [ "$PHASE" != "$LAST_PHASE" ]; then
    echo "    $(date +%H:%M:%S) $PHASE"
    LAST_PHASE="$PHASE"
  fi
done

if [ "$STATUS" != SUCCEEDED ]; then
  # shellcheck disable=SC2016 # the backticks are a JMESPath literal, not shell
  aws codebuild batch-get-builds --ids "$BUILD_ID" \
    --query 'builds[0].phases[?phaseStatus==`FAILED`].[phaseType,contexts[0].message]' --output text >&2 || true
  die "build $STATUS - full log in CloudWatch Logs: /blinder/codebuild"
fi

echo "$TAG" >"$LAST_BUILD"
rm -f "$ZIP"
say "images pushed with tag $TAG. Next: make aws-deploy"
