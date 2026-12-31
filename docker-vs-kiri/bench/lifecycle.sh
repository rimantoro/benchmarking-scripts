#!/usr/bin/env bash
# Measures Docker lifecycle timing metrics.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
trap 'cleanup_bench' EXIT
ensure_image "$ALPINE"

run_rm() {
  local i
  for i in $(seq "$(n_warm 3)"); do
    time_ms "$DOCKER" run --rm --label "$LABEL" "$ALPINE" true >/dev/null
  done
  {
    for i in $(seq "$(n_runs 30)"); do
      time_ms "$DOCKER" run --rm --label "$LABEL" "$ALPINE" true
    done
  } | record run_rm ms ""
}

lifecycle() {
  local i id tmp_create tmp_start tmp_stop tmp_rm
  tmp_create=$(mktemp); tmp_start=$(mktemp); tmp_stop=$(mktemp); tmp_rm=$(mktemp)
  for i in $(seq "$(n_warm 3)"); do
    id=$("$DOCKER" create --init --label "$LABEL" "$ALPINE" sleep infinity)
    "$DOCKER" start "$id" >/dev/null
    "$DOCKER" stop -t 10 "$id" >/dev/null
    "$DOCKER" rm "$id" >/dev/null
  done
  for i in $(seq "$(n_runs 30)"); do
    local t0 t1
    t0=$(now_ms)
    id=$("$DOCKER" create --init --label "$LABEL" "$ALPINE" sleep infinity)
    t1=$(now_ms)
    echo "$((t1 - t0))" >> "$tmp_create"
    time_ms "$DOCKER" start "$id" >> "$tmp_start"
    time_ms "$DOCKER" stop -t 10 "$id" >> "$tmp_stop"
    time_ms "$DOCKER" rm "$id" >> "$tmp_rm"
  done
  record create ms "" < "$tmp_create"
  record start ms "" < "$tmp_start"
  record stop ms "" < "$tmp_stop"
  record rm ms "" < "$tmp_rm"
  rm -f "$tmp_create" "$tmp_start" "$tmp_stop" "$tmp_rm"
}

exec_metric() {
  local i id
  id=$("$DOCKER" run -d --init --label "$LABEL" "$ALPINE" sleep infinity)
  for i in $(seq "$(n_warm 3)"); do
    "$DOCKER" exec "$id" true >/dev/null
  done
  {
    for i in $(seq "$(n_runs 30)"); do
      time_ms "$DOCKER" exec "$id" true
    done
  } | record exec ms ""
  "$DOCKER" rm -f "$id" >/dev/null
}

parallel_run_rm_20() {
  local i
  for i in $(seq "$(n_warm 3)"); do
    seq 20 | xargs -P 20 -I{} "$DOCKER" run --rm --label "$LABEL" "$ALPINE" true >/dev/null 2>&1
  done
  {
    for i in $(seq "$(n_runs 5)"); do
      local t0 t1
      t0=$(now_ms)
      seq 20 | xargs -P 20 -I{} "$DOCKER" run --rm --label "$LABEL" "$ALPINE" true >/dev/null 2>&1
      t1=$(now_ms)
      echo "$((t1 - t0))"
    done
  } | record parallel_run_rm_20 ms ""
}

run_rm
lifecycle
exec_metric
parallel_run_rm_20
