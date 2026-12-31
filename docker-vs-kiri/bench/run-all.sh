#!/usr/bin/env bash
# Runs benchmark sections from lib.sh and writes environment info.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

sections=("$@")
if [ "${#sections[@]}" -eq 0 ]; then
  sections=(footprint lifecycle images inside)
fi

export ENGINE DOCKER QUICK RESULTS

env_file="$(dirname "$RESULTS")/$ENGINE-env.txt"
{
  date
  uname -r
  "$DOCKER" version || true
  "$DOCKER" info 2>&1 | head -40 || true
  nproc
  free -m
} > "$env_file"

for section in "${sections[@]}"; do
  script="$BENCH_DIR/$section.sh"
  if [ -f "$script" ]; then
    "$script"
  else
    log "skip $section (no script)"
  fi
done
