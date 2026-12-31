#!/usr/bin/env bash
# Repeat each fio job FIO_RUNS times (default 3) on layer, volume and bind mount; records fio3_<loc>_<job>.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
BIND_DIR="${BIND_DIR:-$HOME/.cache/kiri-bench/bind}"; mkdir -p "$BIND_DIR"
on_exit() { cleanup_bench; rm -rf "$BIND_DIR"; }
trap on_exit EXIT
TOOLS=bench-tools:latest
$DOCKER build -q -t "$TOOLS" -f "$BENCH_DIR/Dockerfile.tools" "$BENCH_DIR" >/dev/null
$DOCKER volume create --label "$LABEL" bench-vol >/dev/null
runs="${FIO_RUNS:-3}"
for loc in layer volume bind; do
  case "$loc" in layer) largs=(); path=/fio ;; volume) largs=(-v bench-vol:/data); path=/data ;; bind) largs=(-v "$BIND_DIR:/data"); path=/data ;; esac
  for job in randread4k randwrite4k seqread1m seqwrite1m; do
    case "$job" in randread4k) a="--rw=randread --bs=4k" ;; randwrite4k) a="--rw=randwrite --bs=4k" ;; seqread1m) a="--rw=read --bs=1M" ;; seqwrite1m) a="--rw=write --bs=1M" ;; esac
    log "fio $loc $job x$runs"
    for i in $(seq "$runs"); do
      $DOCKER run --rm --label "$LABEL" "${largs[@]}" "$TOOLS" sh -c "mkdir -p $path && fio --name=j --directory=$path $a --size=1G --runtime=20 --time_based --ioengine=psync --direct=1 --output-format=json | jq -r 'if (.jobs[0].read.iops > 0) then .jobs[0].read.iops else .jobs[0].write.iops end'" || echo 0
    done | record "fio3_${loc}_${job}" iops "x$runs"
  done
done
