# Docker Engine vs Kiri on WSL2

The question: can Kiri replace Docker Engine on this WSL2 dev box without losing speed, memory or compatibility?

Status (2026-12-29): done. Both engines benchmarked with the same scripts on the same box, one engine running at a time, no other containers running. GPU is out of scope.

**Answer:** Kiri is much faster at everything the engine itself does (start, stop, run, exec, cold start) and uses about a tenth of the engine memory. CPU, network, Postgres and disk inside containers are the same within noise, because those run on the same kernel and VHD either way. It ran my main project's dev compose stack (Postgres, object storage, a one-shot init job), published ports to Windows and restored a Postgres volume from backup. The catches are that it is beta, tools that ignore `DOCKER_HOST` don't find it while Docker's socket file exists, it keeps a 133 MiB BuildKit container running once you build, and your existing images and volumes don't move over by themselves.

## Environment

| Item | Value |
|---|---|
| Host CPU | Intel Core i5-12400 (WSL gets 6 vCPUs) |
| WSL memory | 8 GB, 4 GB swap (`.wslconfig`) |
| WSL kernel | 6.18.58.1-microsoft-standard-WSL2 |
| WSL settings | `networkingMode=mirrored`, `autoMemoryReclaim=gradual`, `sparseVhd=true` |
| Distro | Ubuntu 26.04.1 LTS, systemd on, cgroup v2 |
| Disk | ext4 VHD, 1007 GB, 5% used |
| GPU | NVIDIA GeForce RTX 3060 Ti (`nvidia-smi` works in WSL; no `nvidia-container-toolkit` package installed) |
| Firewall | iptables 1.8.11 (nf_tables backend) |

## The two engines

| | Docker Engine | Kiri |
|---|---|---|
| Version | 29.9.1, API 1.56 | 0.3.4 (beta), package `kiri-lite`; reports itself as Docker 28.0.0, API 1.48 |
| Stack | dockerd + containerd 2.4.2 + containerd-shim + runc 1.5.2 | one Rust daemon, no containerd, shims or runc |
| Socket | `/var/run/docker.sock` | `/run/kiri/docker.sock`; links `/var/run/docker.sock` only when no other engine owns it |
| CLI | docker-ce-cli, compose 5.6.0, buildx 0.38.0 | ships its own docker CLI, compose and buildx (`kiri-lite` leaves them out) |
| Storage | overlayfs, `/var/lib/docker` | its own store; does not read `/var/lib/docker` |
| GPU | needs nvidia-container-toolkit (not installed) | `sudo kiri gpu setup` writes a CDI spec (beta) |
| License | Apache 2.0 | Apache 2.0 |
| WSL support | standard | Linux .deb documented for Ubuntu 22.04+; running it inside an existing WSL distro is not in its docs |

Kiri facts come from runkiri.com and docs.runkiri.com, read 2026-12-29.

## Docker baseline facts (2026-12-29, before any test)

| Fact | Value |
|---|---|
| dockerd idle RSS | 78.5 MB |
| containerd idle RSS | 44.1 MB |
| Per-container shim RSS | 6.6 MB (1 running container) |
| Images | 15, 8.2 GB |
| Volumes | 22, 3.9 GB |
| Build cache | 95 entries, 7.9 GB |
| Containers | 8 (1 running: a standalone Postgres 16 container) |

## Metrics

Grouped by what matters for this box. Each one says how to measure it.

### 1. Footprint

| Metric | Method |
|---|---|
| Idle daemon RSS | Sum RSS of all engine processes after 5 min idle, no containers (`ps -o rss`). Docker: dockerd + containerd. Kiri: kiri daemon |
| Idle daemon CPU | utime+stime of the engine processes from `/proc/<pid>/stat` over 30 s, as % of one core |
| RSS per running container | Start 20 `alpine sleep infinity` containers, subtract the idle total, divide by 20. Count shims on Docker |
| Install size | Installed package size (`dpkg-query -W -f='${Installed-Size}'`) |

### 2. Startup and lifecycle latency

| Metric | Method |
|---|---|
| Engine cold start | `systemctl start <unit>` until `docker version` answers. 10 runs. Needs sudo, run by hand |
| Engine start after `wsl --shutdown` | Time from WSL boot to API ready |
| `docker run --rm alpine true` | 3 warm-up + 30 timed runs, image already pulled. Median and p95 |
| create / start / stop / rm separately | Same, one step each |
| 20 parallel `run --rm` | Wall time for 20 at once (`xargs -P 20`) |
| `docker exec <ctr> true` | 3 warm-up + 30 runs against one running container |

### 3. Images and builds

| Metric | Method |
|---|---|
| Pull and unpack | `postgres:17-alpine` and one large image, empty cache. Swap engine order between runs to even out network variance. 3 runs |
| Cold build | `bench/build-fixture` (alpine + build-base + gcc of a small C file), `--no-cache`, 3 runs |
| Warm build | Same fixture after changing the last line of `app.c`, 5 runs |
| Disk used for the same image set | `docker system df` after pulling the same images |

### 4. Performance inside containers

| Metric | Method |
|---|---|
| CPU | `sysbench cpu` in a container (should be the same on both; checks for overhead) |
| Disk I/O, container layer | `fio` random 4k read/write and sequential 1M, in the container filesystem |
| Disk I/O, named volume | Same fio job on a named volume |
| Disk I/O, bind mount | Same fio job on a bind mount from `/home` (ext4). Optional: `/mnt/c` (9p) |
| Real workload | `pgbench` against `postgres:17-alpine` on a named volume, scale 50, 60 s, 3 runs |
| Network, published port | `iperf3` host to container through `-p` |
| Network, container to container | `iperf3` between two containers on one user network |
| Port latency from Windows | Reach a published port from Windows (mirrored networking), time with `curl -w` |

### 5. Compatibility (pass/fail)

| Check | Why |
|---|---|
| my main project's dev compose stack (Postgres, object storage, a one-shot init job) comes up healthy | the main daily use |
| healthcheck, depends_on, named volumes, user networks, restart policies | compose features those stacks use |
| `docker buildx build` with cache mounts | builds |
| Published ports reachable from a Windows browser | mirrored networking mode |
| Testcontainers / docker-py through `/var/run/docker.sock` | tools that ignore contexts |
| VS Code Dev Containers | editor integration |
| `docker stats`, `logs -f`, `exec -it`, `cp`, `events` | daily CLI |
| iptables / port publishing does not break WSL networking | Kiri edits firewall rules |

### 6. Stability

| Check | Method |
|---|---|
| Containers survive an engine restart | `restart: unless-stopped` containers come back after `systemctl restart` |
| Recovery after `wsl --shutdown` | Engine and restart-policy containers come back |
| Memory after load | RSS of the engine after the 20-container test, once they are removed |
| Errors in logs | Engine logs after the whole run |

## Rules for a fair run

- Only one engine runs during a test. Stop and disable the other (`docker.service`, `docker.socket`, `containerd`, or `kiri.service`) so it uses no memory and does not own the socket.
- Same images, pulled by digest, on both engines.
- Warm-up runs before timed runs. Report the median and p95, not one run.
- Alternate the engine order for network-bound tests.
- Write down versions, the date and anything else running (Windows load, other WSL distros).
- Keep `/var/lib/docker` untouched so Docker can be switched back on. Back up the volumes before installing Kiri.

## Volume backup

Before installing Kiri, the 5 most recently written volumes were backed up on 2026-12-29 to a backup folder (tar.gz per volume, `SHA256SUMS`, files mode 600, 148 MB):

| Volume | Last write | Note |
|---|---|---|
| standalone Postgres data | 2026-12-29 | used by the running standalone Postgres 16 container; also dumped with `pg_dumpall` because a tar of a live data dir may not be consistent |
| project dev stack Postgres data | 2026-12-28 | |
| project dev stack object storage data | 2026-12-28 | |
| anonymous Postgres 17 volume | 2026-12-25 | no container uses it |
| anonymous Postgres 17 volume | 2026-12-25 | no container uses it |

The other 17 volumes were last written before 2026-12-22 and are not backed up.

## Scripts

| Script | Section |
|---|---|
| `bench/lib.sh` | shared helpers: timing, `/proc` RSS and CPU readers, stats (n, median, p95, min, max), CSV writer, cleanup |
| `bench/footprint.sh` | idle RSS and CPU, RSS per container (20 containers), RSS after cleanup |
| `bench/lifecycle.sh` | run --rm, create/start/stop/rm, exec, 20 parallel runs |
| `bench/images.sh` | pull of `python:3.13-slim`, cold and warm build of `bench/build-fixture` |
| `bench/inside.sh` | sysbench CPU, fio on layer/volume/bind, pgbench, iperf3 |
| `bench/run-all.sh` | runs the sections and saves engine version info |
| `bench/fio-repeat.sh` | every fio job 3 times (the `inside.sh` fio jobs run once and were too noisy) |
| `bench/compat.sh` | 20 pass/fail checks, see Compatibility below |
| `bench/engine-switch.sh` | run as root: `setup` (time Docker cold start, install kiri-lite, switch, time Kiri cold start), `kiri`, `docker`, `status` |

```bash
cd bench
ENGINE=docker ./run-all.sh                 # full run, about 25 min
ENGINE=docker QUICK=1 ./run-all.sh         # 3 repeats, short runs, about 6 min
ENGINE=kiri ./run-all.sh footprint         # one section
DOCKER_HOST=unix:///run/kiri/docker.sock ENGINE=kiri ./run-all.sh   # Kiri, after engine-switch.sh kiri
```

`sudo` needs a terminal, so the switch was run from Windows PowerShell:
`wsl -u root env SUDO_USER=<your-user> ./bench/engine-switch.sh setup` (or `docker` / `kiri`).

Results go to `results/<engine>.csv` (one line per metric) and `results/raw/`. The scripts only create and remove containers, volumes and networks labelled `bench=docker-vs-kiri`, and never prune. They leave the images `bench-tools:latest` and `python:3.13-slim` behind.

`fio`, `sysbench`, `iperf3` and `pgbench` run from container images (`bench/Dockerfile.tools`, `postgres:17-alpine`), so both engines run the same binaries. Nothing needs installing on the host.

### Running compat.sh

`bench/compat.sh` requires `COMPOSE_FILE` (path to a compose file to test) and `BACKUP` (path to a `tar.gz` of a Postgres data dir). Optional: `PG_USER` (default `postgres`), `PG_DB` (default `postgres`), and `PORT_URL` (default `http://127.0.0.1:8025/`).

## Results (2026-12-29)

Medians. Docker 29.9.1 run first (15 min), Kiri 0.3.4 second (14 min), each with the other engine stopped. Full rows with n, p95, min and max are in [`results/docker.csv`](results/docker.csv) and [`results/kiri.csv`](results/kiri.csv); raw samples in `results/raw/`.

| Metric | Docker | Kiri | Kiri vs Docker |
|---|---|---|---|
| build_cold | 29426 ms | 22246 ms | 1.3x faster |
| build_warm | 2838 ms | 1235 ms | 2.3x faster |
| cpu_events_per_s | 13853.37 events/s | 14043.73 events/s | +1% |
| create | 134 ms | 32 ms | 4.2x faster |
| engine_cold_start | 1453 ms | 78.5 ms | 18.5x faster |
| exec | 66 ms | 35 ms | 1.9x faster |
| idle_cpu | 0.13 pct_one_core | 0 pct_one_core | n/a |
| idle_rss | 130.7 MB | 10.2 MB | 12.8x less |
| mem_per_container_total | 6 MB | 5.5 MB | 1.1x less |
| net_container_to_container | 42.71 Gbit/s | 42.9 Gbit/s | +0% |
| net_published_port | 12.6 Gbit/s | 12.95 Gbit/s | +3% |
| parallel_run_rm_20 | 4275 ms | 871 ms | 4.9x faster |
| pgbench_tps | 912.14 tps | 1004.85 tps | +10% |
| pull | 8809 ms | 6626 ms | 1.3x faster |
| rm | 68 ms | 33 ms | 2.1x faster |
| rss_after_cleanup | 140.1 MB | 19.8 MB | 7.1x less |
| rss_per_container_engine | 11.7 MB | 1.9 MB | 6.2x less |
| run_rm | 472 ms | 51.5 ms | 9.2x faster |
| start | 178.5 ms | 38.5 ms | 4.6x faster |
| stop | 245.5 ms | 33 ms | 7.4x faster |

Every cell in the table was checked against the CSVs by script.

Notes on reading it:

- `stop` is 245 ms on Docker and 33 ms on Kiri with `--init` containers. Both stop cleanly; the gap is in the engine, probably the extra hops through containerd and the shim (not measured separately).
- `idle_cpu` 0 on Kiri means under one clock tick in 30 s.
- `mem_per_container_total` (drop in MemAvailable per `sleep` container) is about the same, 6 vs 5.5 MB: the container's own processes cost the same on both. The saving is in the engine (`rss_per_container_engine`, 11.7 vs 1.9 MB), mostly Docker's per-container shim.
- Builds: Kiri runs BuildKit as a container (`moby/buildkit:buildx-stable-1`, label `dev.kiri.builder`) that it starts on the first build and keeps running, 133 MiB. It is not in Kiri's `idle_rss` (measured before any build). Docker's BuildKit is inside dockerd and is in its numbers.
- Install size: kiri-lite 38.7 MB vs docker-ce + containerd.io 200.6 MB (both use the same docker CLI, compose and buildx).

### Disk (fio, 3 runs each, IOPS)

| Location / job | Docker median (min–max) | Kiri median (min–max) |
|---|---|---|
| layer randread4k | 1810.26 (1737.21–1852.11) | 1904.55 (1867.36–2074.35) |
| layer randwrite4k | 2896.16 (174.43–3015.28) | 1536.12 (52.92–1930.25) |
| layer seqread1m | 357.76 (352.91–365.73) | 364.36 (360.76–381.71) |
| layer seqwrite1m | 146.24 (108.75–153.96) | 116.08 (103.69–152.23) |
| volume randread4k | 1917.45 (1836.61–1943.3) | 1787.11 (1771.66–1814.61) |
| volume randwrite4k | 3363.64 (2760.07–5095.6) | 3750.81 (3088.2–5335.08) |
| volume seqread1m | 106.16 (98.89–157.01) | 87.44 (87.18–88.47) |
| volume seqwrite1m | 149.29 (101.84–164.89) | 114.23 (57.3–171.33) |
| bind randread4k | 1802.41 (1759.36–1811.11) | 1809.96 (1685.27–1849.25) |
| bind randwrite4k | 4076.9 (3286.34–5574.92) | 3565.53 (2467.23–4553.82) |
| bind seqread1m | 145.09 (88.03–146.26) | 93.66 (93.06–94.63) |
| bind seqwrite1m | 87.3 (23.82–106.99) | 128.59 (24.1–131.99) |

`psync`, `direct=1`, 1 GB file, 20 s per run. `layer` is the container filesystem, `volume` a named volume, `bind` a bind mount from `/home` (ext4 in the WSL VHD).

Random reads are the same on both (about 1,800–1,900 IOPS everywhere). Every write job has runs that collapse (down to 24–174 IOPS) on both engines, so the medians move by up to 2x between runs; that is the VHD, not the engine. The one gap that held across runs is 4k random write on the container layer, 2,896 vs 1,536 IOPS, but Kiri's best run (1,930) is still below Docker's typical run, so Kiri's layer storage may be slower for small writes. Sequential read on volumes and bind mounts is lower on Kiri (87–94 vs 106–145 IOPS of 1 MB, so MB/s), within Docker's own range. Treat disk as a tie until a longer run shows otherwise. The single-run `fio_*` rows in the CSVs (from `inside.sh`) are superseded by these.

### Engine cold start

`systemctl start` until `docker version` answers, 10 runs: Docker 1,453 ms (p95 1,510), Kiri 78.5 ms (p95 90).

### Compatibility (`bench/compat.sh`)

| Check | Docker | Kiri |
|---|---|---|
| my main project's dev compose stack up `--wait` (healthchecks, `depends_on: service_healthy`, named volumes, one-shot init job) | pass | pass |
| All services healthy or exited 0 | pass | pass |
| Published port from WSL and from Windows (mirrored networking) | pass | pass |
| Postgres on published port | pass | pass |
| compose logs, down -v | pass | pass |
| logs, exec, exec -it, cp both ways, stats, inspect, events | pass | pass |
| restart policy accepted | pass | pass |
| buildx build with `--mount=type=cache` | pass | pass |
| Restore the Postgres data backup tar into a volume and start Postgres 17 on it (tables present) | pass | pass |
| `/var/run/docker.sock` reaches the engine (Testcontainers, docker-py) | pass | **fail** |

The fail: with Docker stopped, `/var/run/docker.sock` is still Docker's (stale) socket file, so Kiri does not take it over (its docs say it links it only when no other engine owns it). Tools that use `DOCKER_HOST` or the `kiri` context work; tools hard-wired to `/var/run/docker.sock` do not, unless Docker is uninstalled or the socket is pointed at Kiri.

Not tested: restart policy surviving an engine restart or `wsl --shutdown`, VS Code Dev Containers, a long soak.

## State after the test

- Docker is the active engine again; the standalone Postgres 16 container is running.
- kiri-lite 0.3.4 stays installed (`/etc/apt/sources.list.d/kiri.list`, key in `/etc/apt/keyrings/kiri.asc`), with a `kiri` docker context. `kiri.service` is stopped but **enabled**, as are Docker's units, so after a WSL restart both start. Docker should win `/var/run/docker.sock`; this was not tested.
- Kiri's store holds the bench images and the BuildKit builder. `sudo apt purge kiri-lite` removes Kiri and everything in its store.
- Images left in Docker by the test: `bench-tools:latest`, `python:3.13-slim`, `alpine:3.22`, `alpine:latest`.

## Switched to Kiri (2026-12-29)

Decided after the test: Kiri is the engine on this box from now on.

1. Final consistent backup of the standalone Postgres data volume with the container stopped (in the backup folder), and the container's config saved (env values in a 0600 file, not in this repo).
2. `engine-switch.sh retire-docker` (as root, from PowerShell with `wsl -u root`): switched to Kiri, enabled `kiri.service`, disabled Docker's units, removed `docker-ce`, `containerd.io` and `docker-ce-rootless-extras`. `docker-ce-cli`, `docker-compose-plugin` and `docker-buildx-plugin` stay. Docker's data is still in `/var/lib/docker` and `/var/lib/containerd`.
3. Kiri now owns `/var/run/docker.sock` (symlink to `/run/kiri/docker.sock`), so the default docker context, Testcontainers and docker-py reach Kiri.
4. The 5 backed-up volumes were restored into Kiri with their original names and labels, so compose still treats the project dev stack volumes as its own. Sizes match the originals.
5. The standalone Postgres 16 container was recreated on Kiri with the same image (`postgres:16-alpine`), port mapping, restart policy and env. Its database matches the `pg_dumpall` taken from Docker.

Not moved: the other 17 Docker volumes, the 15 Docker images (pulled again on demand), and the stopped dev stack containers. To go back: `sudo apt install docker-ce containerd.io`, then `sudo ./engine-switch.sh docker`; the old data in `/var/lib/docker` is untouched.

## If you switch to Kiri

1. `sudo ./engine-switch.sh kiri`, then `sudo systemctl disable docker.service docker.socket containerd.service` so Docker does not start at boot.
2. Rebuild or pull images on Kiri, and restore volumes from a backup folder the way `compat.sh` does (tar into a new volume), or load a `pg_dumpall` SQL dump into a fresh Postgres.
3. Point tools at Kiri: `docker context use kiri`, or `DOCKER_HOST=unix:///run/kiri/docker.sock`. For tools that only use `/var/run/docker.sock`, remove Docker (`sudo apt remove docker-ce containerd.io`, keeping the CLI) so the path is free for Kiri.
4. Remember it is beta: keep the Docker packages (and `/var/lib/docker`) until it has run your daily work for a while.
