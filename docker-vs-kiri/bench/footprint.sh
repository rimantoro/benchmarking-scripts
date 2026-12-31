#!/usr/bin/env bash
# Measures engine footprint: idle RSS/CPU, per-container RSS/mem drop, and post-cleanup RSS.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
trap cleanup_bench EXIT

note="other_running=$(running_count)"

# Step 1: idle RSS
{ for i in $(seq "$(n_runs 10)"); do
  idle_rss_kb=$(engine_rss_kb)
  sleep 1
  awk "BEGIN{printf \"%.1f\\n\", $idle_rss_kb/1024}"
done; } | record idle_rss MB "$note"

# Step 2: idle CPU
ticks_before=$(engine_cpu_ticks)
if [ "$QUICK" = "1" ]; then
  sleep 3
  seconds=3
else
  sleep 30
  seconds=30
fi
ticks_after=$(engine_cpu_ticks)
clk=$(getconf CLK_TCK)
cpu_pct=$(awk "BEGIN{printf \"%.2f\", ($ticks_after-$ticks_before)/$clk/$seconds*100}")
echo "$cpu_pct" | record idle_cpu pct_one_core "$note"

# Step 3: per-container
ensure_image "$ALPINE"
rss_before=$(engine_rss_kb)
mem_before=$(mem_available_kb)
n=$(n_runs 20)
for i in $(seq "$n"); do
  "$DOCKER" run -d --init --label "$LABEL" "$ALPINE" sleep infinity >/dev/null
done
sleep 5
rss_after=$(engine_rss_kb)
mem_after=$(mem_available_kb)
rss_delta_mb=$(awk "BEGIN{printf \"%.1f\", ($rss_after-$rss_before)/1024/$n}")
mem_drop_mb=$(awk "BEGIN{printf \"%.1f\", ($mem_before-$mem_after)/1024/$n}")
echo "$rss_delta_mb" | record rss_per_container_engine MB "$note"
echo "$mem_drop_mb" | record mem_per_container_total MB "$note"

# Step 4: after cleanup
cleanup_bench
if [ "$QUICK" = "1" ]; then
  sleep 2
else
  sleep 10
fi
{ for i in $(seq "$(n_runs 5)"); do
  rss_after_cleanup_kb=$(engine_rss_kb)
  sleep 1
  awk "BEGIN{printf \"%.1f\\n\", $rss_after_cleanup_kb/1024}"
done; } | record rss_after_cleanup MB "$note"
