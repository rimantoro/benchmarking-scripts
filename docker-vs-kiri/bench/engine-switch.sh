#!/usr/bin/env bash
# Install Kiri (kiri-lite) next to Docker, switch which engine runs, and time engine cold starts. Run with sudo.
#   sudo ./engine-switch.sh setup    # time Docker cold start, install kiri-lite, switch to Kiri, time Kiri cold start
#   sudo ./engine-switch.sh kiri     # stop Docker, start Kiri
#   sudo ./engine-switch.sh docker   # stop Kiri, start Docker
#   sudo ./engine-switch.sh status
#   sudo ./engine-switch.sh retire-docker   # Kiri for good: disable and remove Docker Engine, keep CLI, compose, buildx and /var/lib/docker
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
USER_NAME="${SUDO_USER:?run with sudo from your user}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIRI_SOCK=/run/kiri/docker.sock
DOCKER_UNITS=(docker.socket docker.service containerd.service)
COLD_RUNS="${COLD_RUNS:-10}"

say() { echo "[engine-switch $(date +%H:%M:%S)] $*"; }

api_up() { # $1 = docker host
  DOCKER_HOST="$1" docker version --format '{{.Server.Version}}' >/dev/null 2>&1
}

wait_api() { # $1 = docker host; waits up to 60 s
  local i
  for i in $(seq 600); do api_up "$1" && return 0; sleep 0.1; done
  return 1
}

# systemd allows docker.service only a few starts per minute; cold-start loops must clear that limit
unlimit() { systemctl reset-failed "${DOCKER_UNITS[@]}" kiri.service 2>/dev/null || true; }
stop_docker() { systemctl stop "${DOCKER_UNITS[@]}"; }
start_docker() { unlimit; systemctl start containerd.service docker.socket docker.service; wait_api unix:///var/run/docker.sock; }
stop_kiri() { systemctl stop kiri.service 2>/dev/null || true; }
start_kiri() { unlimit; systemctl start kiri.service; wait_api "unix://$KIRI_SOCK"; }

to_kiri() { stop_docker; start_kiri; say "Kiri running, Docker stopped"; }
to_docker() { stop_kiri; start_docker; say "Docker running, Kiri stopped"; }

# Time stop -> start -> API answers, COLD_RUNS times. $1 = engine name
coldstart() {
  local engine="$1" i t0 t1 out
  out="$(mktemp)"
  for i in $(seq "$COLD_RUNS"); do
    if [ "$engine" = docker ]; then
      stop_docker; unlimit; sleep 2
      t0=$(date +%s%N); systemctl start containerd.service docker.socket docker.service
      wait_api unix:///var/run/docker.sock || { say "docker API did not come up"; return 1; }
    else
      stop_kiri; unlimit; sleep 2
      t0=$(date +%s%N); systemctl start kiri.service
      wait_api "unix://$KIRI_SOCK" || { say "kiri API did not come up"; return 1; }
    fi
    t1=$(date +%s%N)
    echo $(( (t1 - t0) / 1000000 )) >> "$out"
  done
  # record through lib.sh as the invoking user so results stay user-owned
  chmod 644 "$out"
  sudo -u "$USER_NAME" env ENGINE="$engine" bash -c "source '$HERE/lib.sh'; record engine_cold_start ms 'systemctl start to API ready' < '$out'"
  rm -f "$out"
}

install_kiri() {
  if dpkg -s kiri-lite >/dev/null 2>&1; then say "kiri-lite already installed"; return; fi
  install -d /etc/apt/keyrings
  curl -fsSL https://download.runkiri.com/kiri-archive-key.asc -o /etc/apt/keyrings/kiri.asc
  echo "deb [signed-by=/etc/apt/keyrings/kiri.asc] https://download.runkiri.com stable main" > /etc/apt/sources.list.d/kiri.list
  apt-get update -o Dir::Etc::sourcelist=sources.list.d/kiri.list -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0
  DEBIAN_FRONTEND=noninteractive apt-get install -y kiri-lite
  kiri host-access "$USER_NAME"
  # kiri-lite has no docker CLI: give the user a context for the existing one
  sudo -u "$USER_NAME" docker context inspect kiri >/dev/null 2>&1 \
    || sudo -u "$USER_NAME" docker context create kiri --docker "host=unix://$KIRI_SOCK" >/dev/null
  say "kiri-lite $(dpkg-query -W -f='${Version}' kiri-lite) installed"
}

status() {
  for u in "${DOCKER_UNITS[@]}" kiri.service; do printf '%-20s %s\n' "$u" "$(systemctl is-active "$u" 2>/dev/null || true)"; done
  ls -l /var/run/docker.sock "$KIRI_SOCK" 2>&1 || true
}

retire_docker() {
  to_kiri
  systemctl disable "${DOCKER_UNITS[@]}" 2>/dev/null || true
  systemctl enable kiri.service
  # the engine only; docker-ce-cli, docker-buildx-plugin and docker-compose-plugin stay. apt remove keeps /var/lib/docker
  DEBIAN_FRONTEND=noninteractive apt-get remove -y docker-ce docker-ce-rootless-extras containerd.io
  # Docker leaves its socket file behind, and Kiri only takes /var/run/docker.sock over when it is free
  if [ -S /var/run/docker.sock ] && [ ! -L /var/run/docker.sock ]; then rm -f /var/run/docker.sock; fi
  systemctl restart kiri.service
  wait_api "unix://$KIRI_SOCK"
  if ! api_up unix:///var/run/docker.sock; then
    say "Kiri did not link /var/run/docker.sock; linking it by hand (redo after reboot if it does not stick)"
    ln -sfn "$KIRI_SOCK" /var/run/docker.sock
  fi
  say "/var/run/docker.sock -> $(DOCKER_HOST=unix:///var/run/docker.sock docker version --format '{{.Server.Version}} ({{.Server.Os}})' 2>&1)"
  say "Docker Engine removed. Its data is still in /var/lib/docker and /var/lib/containerd; delete them once Kiri has proved itself."
}

# if setup dies half way, leave Docker running rather than no engine at all
on_fail() { say "failed; starting Docker again"; stop_kiri; start_docker || say "Docker did not start: check journalctl -u docker"; }

case "${1:-}" in
  setup)
    trap on_fail ERR
    say "Docker cold start x$COLD_RUNS"; stop_kiri; coldstart docker
    say "install kiri-lite"; install_kiri
    say "switch to Kiri"; to_kiri
    say "Kiri cold start x$COLD_RUNS"; coldstart kiri
    status ;;
  kiri) to_kiri; status ;;
  docker) to_docker; status ;;
  status) status ;;
  retire-docker) retire_docker; status ;;
  *) sed -n '2,6p' "$0"; exit 2 ;;
esac
