#!/usr/bin/env bash
# Pull and build benchmark for images.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"
on_exit() {
  rm -rf "${tmp:-}" 2>/dev/null || true
  cleanup_bench
}
trap on_exit EXIT

PULL_IMAGE="${PULL_IMAGE:-python:3.13-slim}"

log "pull test"
if [ -n "$($DOCKER ps -aq --filter ancestor="$PULL_IMAGE")" ]; then
  log "pull test skipped: image in use"
else
  {
    for i in $(seq "$(n_runs 3)"); do
      $DOCKER rmi -f "$PULL_IMAGE" >/dev/null 2>&1 || true
      time_ms $DOCKER pull "$PULL_IMAGE"
    done
  } | record pull ms "$PULL_IMAGE"
fi

log "cold build"
{
  for i in $(seq "$(n_runs 3)"); do
    time_ms $DOCKER build --no-cache -t bench-fixture:latest --label "$LABEL" "$BENCH_DIR/build-fixture"
  done
} | record build_cold ms ""

log "warm build"
tmp="$(mktemp -d)"
cp -r "$BENCH_DIR/build-fixture" "$tmp/build-fixture"
$DOCKER build -t bench-fixture:latest --label "$LABEL" "$tmp/build-fixture" >/dev/null
{
  for i in $(seq "$(n_runs 5)"); do
    sed -i '$ s|.*|// rev '"$i"'|' "$tmp/build-fixture/app.c"
    time_ms $DOCKER build -t bench-fixture:latest --label "$LABEL" "$tmp/build-fixture"
  done
} | record build_warm ms "one source line changed"

log "cleanup"
$DOCKER rmi -f bench-fixture:latest >/dev/null 2>&1 || true
