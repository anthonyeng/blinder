#!/usr/bin/env bash
# Creates the Blinder topics. Safe to run again: existing topics are left alone.
set -euo pipefail
BROKERS="${BROKERS:-redpanda:9092}"
for topic in frames.kept frames.ready frames.deleted alerts qa detections scene danger; do
  rpk topic create "$topic" --partitions 3 --replicas 1 -X brokers="$BROKERS" 2>&1 \
    | grep -v -E "TOPIC_ALREADY_EXISTS" || true
done
rpk topic list -X brokers="$BROKERS"
