#!/usr/bin/env bash
# Creates the Blinder topics. Safe to run again: existing topics are left alone, except that
# every topic (new or old) gets the frames' retention: messages name people's frames, detections
# and scene text, so they live as long as the frames (RETENTION_SECONDS, default 600 s), not
# Redpanda's default 7 days. Redpanda deletes whole closed segments only, so segments roll every
# minute (its cluster minimum for segment.ms is 10 minutes by default: lowered here).
# The services set the same on every start (server/blinder/bus/kafka.py).
set -euo pipefail
BROKERS="${BROKERS:-redpanda:9092}"
RETENTION_MS=$(( ${RETENTION_SECONDS:-600} * 1000 ))
SEGMENT_MS=$(( RETENTION_MS < 60000 ? RETENTION_MS : 60000 ))
rpk cluster config set log_segment_ms_min "$SEGMENT_MS" -X brokers="$BROKERS" -X admin.hosts="${BROKERS%%:*}:9644" \
  || echo "could not lower log_segment_ms_min: segments roll every 10 minutes instead"
for topic in frames.kept frames.ready frames.deleted alerts qa detections scene danger; do
  rpk topic create "$topic" --partitions 3 --replicas 1 -X brokers="$BROKERS" 2>&1 \
    | grep -v -E "TOPIC_ALREADY_EXISTS" || true
  rpk topic alter-config "$topic" --set retention.ms="$RETENTION_MS" --set segment.ms="$SEGMENT_MS" \
    -X brokers="$BROKERS"
done
rpk topic list -X brokers="$BROKERS"
