#!/usr/bin/env bash
# Pass/fail compatibility checks against the active engine; writes results/compat-<engine>.txt.
# Uses a throwaway compose project (kiricompat), so the real stack and its volumes are not touched.
#
# Required env vars:
#   COMPOSE_FILE  path to a compose file to test
#   BACKUP        path to a tar.gz backup of a Postgres data dir
# Optional env vars:
#   PG_USER       Postgres user for the restored backup check (default: postgres)
#   PG_DB         Postgres database for the restored backup check (default: postgres)
#   PORT_URL      published HTTP URL checked from WSL and Windows (default: http://127.0.0.1:8025/)
set -uo pipefail
source "$(dirname "$0")/lib.sh"

: "${COMPOSE_FILE:?set COMPOSE_FILE to a compose file to test}"
: "${BACKUP:?set BACKUP to a tar.gz of a Postgres data dir}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-postgres}"
PORT_URL="${PORT_URL:-http://127.0.0.1:8025/}"
OUT="$(dirname "$RESULTS")/compat-$ENGINE.txt"
PROJ=kiricompat
: > "$OUT"

check() { # NAME CMD... ; records PASS/FAIL with the first error line
  local name="$1"; shift
  local err
  if err=$("$@" 2>&1); then echo "PASS  $name" | tee -a "$OUT"
  else echo "FAIL  $name: $(echo "$err" | grep -v '^\s*$' | tail -1 | cut -c1-160)" | tee -a "$OUT"; fi
}

compose() { $DOCKER compose -p "$PROJ" -f "$COMPOSE_FILE" "$@"; }

on_exit() {
  compose down -v --remove-orphans >/dev/null 2>&1 || true
  cleanup_bench
  rm -rf "${tmpb:-}"
}
trap on_exit EXIT

log "compose stack (healthcheck, depends_on service_healthy, named volumes, one-shot init job)"
check "compose up --wait" compose up -d --wait --wait-timeout 180
check "all compose services healthy or exited 0" bash -c "$DOCKER compose -p $PROJ -f '$COMPOSE_FILE' ps -a --format '{{.Service}} {{.State}} {{.Health}} {{.ExitCode}}' | awk '{ if (\$2==\"running\" && (\$3==\"healthy\" || NF==3)) next; if (\$2==\"exited\" && \$NF==0) next; bad=1; print } END { exit bad }'"
check "published port from WSL" curl -fsS -o /dev/null --max-time 5 "$PORT_URL"
check "published port from Windows" bash -c "powershell.exe -NoProfile -Command \"(Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 $PORT_URL).StatusCode\" | tr -d '\r' | grep -qx 200"
check "postgres reachable on published port 5432" bash -c "$DOCKER run --rm --label $LABEL --network host postgres:17-alpine pg_isready -h 127.0.0.1 -p 5432"
check "compose logs" compose logs --tail 5 postgres
check "compose down -v" compose down -v --remove-orphans

log "daily CLI"
cid=$($DOCKER run -d --init --label "$LABEL" "$ALPINE" sh -c 'echo hello-log; sleep infinity')
sleep 1
check "logs" bash -c "$DOCKER logs $cid | grep -q hello-log"
check "exec" $DOCKER exec "$cid" true
check "exec -it (pty)" script -qec "$DOCKER exec -it $cid true" /dev/null
check "cp host to container" bash -c "f=\$(mktemp) && echo x > \"\$f\" && $DOCKER cp \"\$f\" $cid:/x && rm -f \"\$f\""
check "cp container to host" bash -c "$DOCKER cp $cid:/etc/hostname - >/dev/null"
check "stats --no-stream" $DOCKER stats --no-stream "$cid"
check "inspect" $DOCKER inspect "$cid"
check "events" bash -c "timeout 3 $DOCKER events --since 1m --until 0s | head -1 | grep -q ."
check "restart policy (unless-stopped) accepted" $DOCKER run -d --label "$LABEL" --restart unless-stopped "$ALPINE" true
$DOCKER rm -f "$cid" >/dev/null 2>&1

log "build"
tmpb=$(mktemp -d)
printf 'FROM %s\nRUN --mount=type=cache,target=/var/cache/apk apk add curl\n' "$ALPINE" > "$tmpb/Dockerfile"
check "buildx build with cache mount" $DOCKER buildx build --label "$LABEL" -t bench-compat:latest "$tmpb"
$DOCKER rmi -f bench-compat:latest >/dev/null 2>&1

log "volume restore from backup"
$DOCKER volume create --label "$LABEL" bench-restore >/dev/null
check "restore tar into a volume" $DOCKER run --rm --label "$LABEL" -v bench-restore:/dst -v "$(dirname "$BACKUP")":/b:ro "$ALPINE" tar -C /dst -xzf "/b/$(basename "$BACKUP")"
$DOCKER run -d --label "$LABEL" --name bench-restore-pg -v bench-restore:/var/lib/postgresql/data postgres:17-alpine >/dev/null 2>&1
for i in $(seq 30); do $DOCKER exec bench-restore-pg pg_isready >/dev/null 2>&1 && break; sleep 1; done
check "restored postgres starts and has tables" bash -c "n=\$($DOCKER exec bench-restore-pg psql -U '$PG_USER' -d '$PG_DB' -tAc \"select count(*) from information_schema.tables where table_schema not in ('pg_catalog','information_schema')\"); echo tables=\$n; [ \"\$n\" -gt 0 ]"

log "socket for tools that ignore contexts"
check "/var/run/docker.sock answers with this engine" bash -c "curl -fsS --max-time 3 --unix-socket /var/run/docker.sock http://x/version | grep -q '\"Version\":\"$($DOCKER version --format '{{.Server.Version}}')\"'"

log "done: $(grep -c ^PASS "$OUT") pass, $(grep -c ^FAIL "$OUT") fail -> $OUT"
