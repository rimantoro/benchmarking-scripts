#!/usr/bin/env bash
# Inside-bench: CPU, disk (fio), Postgres (pgbench), network (iperf3).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

BIND_DIR="${BIND_DIR:-$HOME/.cache/kiri-bench/bind}"
mkdir -p "$BIND_DIR"

on_exit() {
  cleanup_bench
  rm -rf "$BIND_DIR"
}
trap on_exit EXIT

TOOLS=bench-tools:latest
$DOCKER build -t "$TOOLS" -f "$BENCH_DIR/Dockerfile.tools" "$BENCH_DIR" >/dev/null
ensure_image postgres:17-alpine

trun() {
  $DOCKER run --rm --label "$LABEL" "$@"
}

log "CPU"
n=$(n_runs 3)
t=20
[ "$QUICK" = "1" ] && t=5
for i in $(seq "$n"); do
  out=$(trun "$TOOLS" sysbench cpu --threads="$(nproc)" --time="$t" run 2>/dev/null)
  echo "$out" | awk '/events per second:/ {print $NF}'
done | record cpu_events_per_s events/s ""

log "Disk (fio)"
$DOCKER volume create --label "$LABEL" bench-vol >/dev/null

loc_path() {
  case "$1" in
    layer) echo "/fio" ;;
    volume|bind) echo "/data" ;;
  esac
}

job_args() {
  case "$1" in
    randread4k) echo "--rw=randread --bs=4k" ;;
    randwrite4k) echo "--rw=randwrite --bs=4k" ;;
    seqread1m) echo "--rw=read --bs=1M" ;;
    seqwrite1m) echo "--rw=write --bs=1M" ;;
  esac
}

for loc in layer volume bind; do
  for job in randread4k randwrite4k seqread1m seqwrite1m; do
    path=$(loc_path "$loc")
    args=$(job_args "$job")
    size_runtime="--size=1G --runtime=20"
    [ "$QUICK" = "1" ] && size_runtime="--size=128M --runtime=5"
    case "$loc" in
      layer) largs=() ;;
      volume) largs=(-v bench-vol:/data) ;;
      bind) largs=(-v "$BIND_DIR:/data") ;;
    esac
    if out=$(trun "${largs[@]}" "$TOOLS" sh -c "mkdir -p $path && fio --name=j --directory=$path $args $size_runtime --time_based --ioengine=psync --direct=1 --numjobs=1 --group_reporting --output-format=json | jq -r \"if (.jobs[0].read.iops > 0) then .jobs[0].read.iops else .jobs[0].write.iops end\""); then
      echo "$out" | record "fio_${loc}_${job}" iops ""
    else
      log "fio ${loc}/${job} failed"
      echo 0 | record "fio_${loc}_${job}" iops "failed"
    fi
  done
done

log "Postgres (pgbench)"
$DOCKER volume create --label "$LABEL" bench-pg >/dev/null
$DOCKER run -d --label "$LABEL" --name bench-pg -e POSTGRES_PASSWORD=bench -v bench-pg:/var/lib/postgresql/data postgres:17-alpine >/dev/null

tries=0
until $DOCKER exec bench-pg pg_isready -U postgres >/dev/null 2>&1; do
  tries=$((tries+1))
  [ "$tries" -ge 60 ] && { log "pg_isready timeout"; break; }
  sleep 1
done
sleep 3

s=50
[ "$QUICK" = "1" ] && s=5
$DOCKER exec bench-pg pgbench -U postgres -i -s "$s" postgres >/dev/null 2>&1

n=$(n_runs 3)
for i in $(seq "$n"); do
  t=60
  [ "$QUICK" = "1" ] && t=10
  out=$($DOCKER exec bench-pg pgbench -U postgres -c 8 -j 4 -T "$t" postgres 2>/dev/null)
  echo "$out" | awk '/^tps = / && /without initial connection time/ {print $3}'
done | record pgbench_tps tps "scale 50 c8 j4"

$DOCKER rm -f bench-pg >/dev/null

log "Network (iperf3)"
$DOCKER network create --label "$LABEL" bench-net >/dev/null
$DOCKER run -d --label "$LABEL" --name bench-iperf --network bench-net -p 5201:5201 "$TOOLS" iperf3 -s >/dev/null
sleep 2

n=$(n_runs 3)
for i in $(seq "$n"); do
  t=10
  [ "$QUICK" = "1" ] && t=3
  out=$(trun --network host "$TOOLS" sh -c "iperf3 -c 127.0.0.1 -p 5201 -t $t -J | jq \".end.sum_received.bits_per_second / 1e9\"")
  echo "$out"
done | record net_published_port Gbit/s ""

for i in $(seq "$n"); do
  t=10
  [ "$QUICK" = "1" ] && t=3
  out=$(trun --network bench-net "$TOOLS" sh -c "iperf3 -c bench-iperf -t $t -J | jq \".end.sum_received.bits_per_second / 1e9\"")
  echo "$out"
done | record net_container_to_container Gbit/s ""

$DOCKER rm -f bench-iperf >/dev/null

log "done"
