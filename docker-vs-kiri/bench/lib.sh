#!/usr/bin/env bash
# docker-vs-kiri benchmark library

ENGINE="${ENGINE:-}"
if [ -z "$ENGINE" ] || { [ "$ENGINE" != "docker" ] && [ "$ENGINE" != "kiri" ]; }; then
  echo "ENGINE must be docker or kiri" >&2
  exit 2
fi

DOCKER="${DOCKER:-docker}"
ALPINE="${ALPINE:-alpine:3.22}"
LABEL="bench=docker-vs-kiri"
QUICK="${QUICK:-0}"
if [ "$ENGINE" = "docker" ]; then
  ENGINE_PROCS="${ENGINE_PROCS:-dockerd containerd}"
else
  ENGINE_PROCS="${ENGINE_PROCS:-kiri}"
fi

BENCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS="${RESULTS:-$BENCH_DIR/../results/$ENGINE.csv}"
mkdir -p "$(dirname "$RESULTS")"
RAW_DIR="$(dirname "$RESULTS")/raw"
mkdir -p "$RAW_DIR"

n_runs() {
  local n="$1"
  if [ "$QUICK" = "1" ]; then echo 3; else echo "$n"; fi
}

n_warm() {
  local n="$1"
  if [ "$QUICK" = "1" ]; then echo 1; else echo "$n"; fi
}

now_ms() {
  echo $(( $(date +%s%N) / 1000000 ))
}

time_ms() {
  local cmd="$*"
  local start end elapsed
  start="$(now_ms)"
  if "$@" >/dev/null 2>&1; then
    end="$(now_ms)"
    elapsed=$(( end - start ))
    echo "$elapsed"
  else
    echo "time_ms: failed: $cmd" >&2
    return 1
  fi
}

engine_pids() {
  local procs="$ENGINE_PROCS"
  ps -eo pid=,comm= | awk -v procs="$procs" '
    {
      for (i = 1; i <= split(procs, a, " "); i++) {
        if ($2 ~ "^" a[i]) { print $1; break }
      }
    }'
}

engine_rss_kb() {
  local total=0 pid
  for pid in $(engine_pids); do
    [ -r "/proc/$pid/status" ] || continue
    local rss
    rss=$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status")
    [ -n "$rss" ] && total=$(( total + rss ))
  done
  echo "$total"
}

engine_cpu_ticks() {
  local total=0 pid
  for pid in $(engine_pids); do
    [ -r "/proc/$pid/stat" ] || continue
    local ticks
    ticks=$(awk '{
      p = 0; for (i = length($0); i > 0; i--) if (substr($0, i, 1) == ")") { p = i; break }
      rest = substr($0, p + 2)
      split(rest, f)
      print f[12] + f[13]
    }' "/proc/$pid/stat")
    [ -n "$ticks" ] && total=$(( total + ticks ))
  done
  echo "$total"
}

mem_available_kb() {
  awk '/^MemAvailable:/ {print $2}' /proc/meminfo
}

stats() {
  sort -n | awk '
    function fmt(x,   s) {
      s = sprintf("%.2f", x)
      if (index(s, ".")) sub(/\.?0+$/, "", s)
      return s
    }
    { a[NR] = $1 }
    END {
      n = NR
      if (n == 0) { print "0 0 0 0 0"; exit }
      # median
      if (n % 2 == 1) med = a[(n+1)/2]
      else med = (a[n/2] + a[n/2+1]) / 2
      # p95: index ceil(0.95*n) 1-based
      idx = int(0.95 * n + 0.999999)
      if (idx < 1) idx = 1
      if (idx > n) idx = n
      p95 = a[idx]
      min = a[1]
      max = a[n]
      printf "%d %s %s %s %s\n", n, fmt(med), fmt(p95), fmt(min), fmt(max)
    }'
}

record() {
  local metric="$1" unit="$2" note="$3"
  local raw="$RAW_DIR/$ENGINE-$metric.txt"
  cat > "$raw"
  local stats_line
  stats_line="$(stats < "$raw")"
  local n median p95 min max
  set -- $stats_line
  n="$1"; median="$2"; p95="$3"; min="$4"; max="$5"
  local date_iso
  date_iso="$(date -Iseconds)"
  local note_clean
  note_clean="${note//,/;}"
  if [ ! -f "$RESULTS" ]; then
    echo "date,engine,metric,n,median,p95,min,max,unit,note" > "$RESULTS"
  fi
  echo "$date_iso,$ENGINE,$metric,$n,$median,$p95,$min,$max,$unit,$note_clean" >> "$RESULTS"
  echo "$metric: median=$median p95=$p95 $unit"
}

cleanup_bench() {
  $DOCKER ps -aq --filter label=$LABEL | xargs -r $DOCKER rm -f >/dev/null 2>&1 || true
  $DOCKER volume ls -q --filter label=$LABEL | xargs -r $DOCKER volume rm -f >/dev/null 2>&1 || true
  $DOCKER network ls -q --filter label=$LABEL | xargs -r $DOCKER network rm >/dev/null 2>&1 || true
}

running_count() {
  local total labeled
  total=$($DOCKER ps -q | wc -l)
  labeled=$($DOCKER ps -q --filter label=$LABEL | wc -l)
  echo $(( total - labeled ))
}

ensure_image() {
  local img="$1"
  if ! $DOCKER image inspect "$img" >/dev/null 2>&1; then
    $DOCKER pull "$img"
  fi
}

log() {
  echo "[bench $(date +%H:%M:%S)] $*" >&2
}
