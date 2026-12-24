#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Supervisor of the ephemeral self-hosted runners (ADR-0197). Keeps two tiers
# of runner containers alive, each slot with its own cache volume and its own
# internal network:
#   main  label kinolune-175-main: push/dispatch/schedule on main
#   pr    label kinolune-175-pr:   pull requests from this repository's branches
# The pr tier also has light slots (label kinolune-175-pr-light, CI-019): the
# same trust, guard and isolation, little CPU and memory, for the checks that
# take seconds and must not queue behind builds.
# For every job a slot asks GitHub for a single-use just-in-time runner config
# (labels and name fixed server-side), passes it to a fresh container on stdin,
# waits for the one job to finish and starts the next container. A watchdog
# kills runners when the shared disk runs low or a container grows too big.
# Runs as a systemd --user service (kinolune-runner.service);
# `supervisor.sh build` builds the images, `supervisor.sh stop` removes our
# containers.
#
# Settings (environment, or the file in KR_ENV_FILE):
#   KR_REPO             owner/repo                         (DenisHumen/kinolune)
#   KR_MAIN_SLOTS       runners for main                   (1)
#   KR_PR_SLOTS         runners for pull requests          (3)
#   KR_LIGHT_SLOTS      light runners for pull requests    (2)
#   KR_CPUSET           CPUs shared by all runners         (16-31: 16 threads)
#   KR_MEMORY           memory cap per runner              (12g)
#   KR_CACHE_MAX_GB     cache volume size guard            (80)
#   KR_DISK_PATH        filesystem of the Docker root      (/)
#   KR_DISK_MIN_GB      kill all runners below this free   (150)
#   KR_CONTAINER_MAX_GB kill a runner whose layer is above (100)
#   GH_CONFIG_DIR       gh login that may manage runners of KR_REPO
#                       (fine-grained token: Administration read/write on
#                       this repository only, see README)
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
[ -n "${KR_ENV_FILE:-}" ] && [ -f "$KR_ENV_FILE" ] && . "$KR_ENV_FILE"

KR_REPO="${KR_REPO:-DenisHumen/kinolune}"
KR_MAIN_SLOTS="${KR_MAIN_SLOTS:-1}"
KR_PR_SLOTS="${KR_PR_SLOTS:-3}"
KR_LIGHT_SLOTS="${KR_LIGHT_SLOTS:-2}"
KR_CPUSET="${KR_CPUSET:-16-31}"
KR_MEMORY="${KR_MEMORY:-12g}"
KR_CACHE_MAX_GB="${KR_CACHE_MAX_GB:-80}"
KR_DISK_PATH="${KR_DISK_PATH:-/}"
KR_DISK_MIN_GB="${KR_DISK_MIN_GB:-150}"
KR_CONTAINER_MAX_GB="${KR_CONTAINER_MAX_GB:-100}"
IMAGE="kinolune-runner:local"
PROXY_IMAGE="kinolune-runner-proxy:local"
NET_OUT="kinolune-runner-egress"
PROXY="kinolune-runner-proxy"
RUNNERS='^kinolune-runner-(main|pr)-[0-9]+-'
# Tests start servers on the container's own address: go there directly. The
# slot network has no route anywhere else, so this opens nothing.
NO_PROXY_LIST="localhost,127.0.0.1,127.0.0.0/8,::1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }

build() {
  docker build --pull -t "$IMAGE" "$here"
  build_proxy
}

build_proxy() {
  docker build --pull --no-cache -t "$PROXY_IMAGE" "$here/proxy"
}

start_proxy() {
  docker rm -f "$PROXY" >/dev/null 2>&1 || true
  docker run -d --name "$PROXY" --restart unless-stopped \
    --network "$NET_OUT" --cpus 2 --memory 256m --memory-swap 256m \
    --pids-limit 256 --read-only \
    --tmpfs /var/run/squid:size=16m --tmpfs /var/spool/squid:size=16m \
    --tmpfs /var/log/squid:size=16m --tmpfs /tmp:size=16m \
    --cap-drop ALL --security-opt no-new-privileges \
    --label kinolune-runner=1 "$PROXY_IMAGE" >/dev/null
}

# One internal network per slot: no gateway address on the host bridge, so
# no route to the LAN, the host or the internet, and no reach into the other
# slots. Only the proxy is attached to every network.
ensure_network() {
  local net="kinolune-runner-int-$1"
  docker network inspect "$NET_OUT" >/dev/null 2>&1 ||
    docker network create --label kinolune-runner=1 "$NET_OUT" >/dev/null
  docker container inspect -f '{{.State.Running}}' "$PROXY" 2>/dev/null | grep -q true ||
    start_proxy
  docker network inspect "$net" >/dev/null 2>&1 ||
    docker network create --internal \
      -o com.docker.network.bridge.inhibit_ipv4=true \
      --label kinolune-runner=1 "$net" >/dev/null
  docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' "$net" | grep -qw "$PROXY" ||
    docker network connect "$net" "$PROXY"
}

# Single-use runner config bound to this name and these labels.
jit_config() {
  local name="$1" label="$2"
  gh api -X POST "repos/$KR_REPO/actions/runners/generate-jitconfig" \
    -f name="$name" -F runner_group_id=1 -f work_folder=_work \
    -f 'labels[]=self-hosted' -f "labels[]=kinolune-175-$label" \
    --jq .encoded_jit_config
}

# Offline registrations left by killed containers: GitHub keeps them until
# deleted. Names of running containers are never touched.
drop_stale() {
  local live
  live="$(docker ps --format '{{.Names}}' | grep -E "$RUNNERS" || true)"
  gh api "repos/$KR_REPO/actions/runners?per_page=100" \
    --jq '.runners[] | select(.status=="offline" and (.name|startswith("kinolune-runner-"))) | "\(.id) \(.name)"' |
    while read -r id name; do
      grep -qx "$name" <<<"$live" && continue
      gh api -X DELETE "repos/$KR_REPO/actions/runners/$id" >/dev/null 2>&1 &&
        log "deregistered stale $name"
    done
}

# Arguments: tier, slot number, [label suffix, CPUs, memory]. The guard takes
# the tier from the runner name, so a light slot is an ordinary pr slot to it.
slot_loop() {
  local tier="$1" n="$2" label="${3:-$1}" cpus="${4:-16}" memory="${5:-$KR_MEMORY}"
  local slot="$tier-$n" name cfg
  while true; do
    ensure_network "$slot"
    name="kinolune-runner-$slot-$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    if ! cfg="$(jit_config "$name" "$label")" || [ -z "$cfg" ]; then
      log "slot $slot: no JIT config, retry in 60 s"
      sleep 60
      continue
    fi
    log "slot $slot: start $name"
    # The config goes in on stdin only: not in `docker inspect`, not in ps.
    printf '%s\n' "$cfg" | docker run -i --rm --name "$name" \
      --label kinolune-runner=1 \
      --network "kinolune-runner-int-$slot" \
      --cpus "$cpus" --cpuset-cpus "$KR_CPUSET" --cpu-shares 512 \
      --memory "$memory" --memory-swap "$memory" --pids-limit 16384 \
      --cap-drop ALL --security-opt no-new-privileges \
      -v "kinolune-runner-cache-$slot:/home/runner/cache" \
      -e KR_CACHE_MAX_GB="$KR_CACHE_MAX_GB" \
      -e http_proxy="http://$PROXY:3128" -e https_proxy="http://$PROXY:3128" \
      -e HTTP_PROXY="http://$PROXY:3128" -e HTTPS_PROXY="http://$PROXY:3128" \
      -e no_proxy="$NO_PROXY_LIST" -e NO_PROXY="$NO_PROXY_LIST" \
      "$IMAGE" 2>&1 | grep --line-buffered -vE '^\[(RUNNER|WORKER) ' | sed -u "s/^/[$slot] /" ||
      log "slot $slot: $name exited with error"
    unset cfg
    sleep 5
  done
}

# Disk guard for the shared host: the container layers have no size quota.
watchdog() {
  local free_gb name size
  while true; do
    sleep 30
    free_gb=$(($(df -Pk "$KR_DISK_PATH" | awk 'NR==2{print $4}') / 1048576))
    if [ "$free_gb" -lt "$KR_DISK_MIN_GB" ]; then
      # Kill the runner that wrote the most, one per tick, until there is room.
      name="$(docker ps --format '{{.Names}}' | grep -E "$RUNNERS" | while read -r n; do
        printf '%s %s\n' "$(docker container inspect --size -f '{{.SizeRw}}' "$n" 2>/dev/null || echo 0)" "$n"
      done | sort -rn | awk 'NR==1{print $2}')"
      if [ -n "$name" ]; then
        log "watchdog: only ${free_gb} GiB free on $KR_DISK_PATH: killing $name"
        docker kill "$name" >/dev/null 2>&1 || true
      fi
      continue
    fi
    docker ps --format '{{.Names}}' | grep -E "$RUNNERS" | while read -r name; do
      size="$(docker container inspect --size -f '{{.SizeRw}}' "$name" 2>/dev/null || echo 0)"
      if [ "$((size / 1073741824))" -ge "$KR_CONTAINER_MAX_GB" ]; then
        log "watchdog: $name wrote $((size / 1073741824)) GiB: killing"
        docker kill "$name" >/dev/null 2>&1 || true
      fi
    done
  done
}

# Monthly proxy rebuild (squid security updates), swapped in only while no
# runner is busy with a job.
proxy_refresh() {
  local created age busy
  while true; do
    sleep 3600
    created="$(docker image inspect -f '{{.Created}}' "$PROXY_IMAGE" 2>/dev/null)" || continue
    age=$((($(date +%s) - $(date -d "$created" +%s)) / 86400))
    [ "$age" -ge 30 ] || continue
    busy="$(gh api "repos/$KR_REPO/actions/runners?per_page=100" \
      --jq '[.runners[] | select(.busy and (.name|startswith("kinolune-runner-")))] | length' || echo 1)"
    [ "$busy" = 0 ] || continue
    log "proxy image is $age days old: rebuilding"
    nice -n 10 docker build --pull --no-cache -q -t "$PROXY_IMAGE" "$here/proxy" >/dev/null &&
      start_proxy && for net in $(docker network ls -q --filter label=kinolune-runner=1 --filter name=kinolune-runner-int-); do
        docker network connect "$net" "$PROXY" 2>/dev/null || true
      done
  done
}

# SIGTERM first so a runner closes its GitHub session, then remove.
stop_all() {
  local ids
  ids="$(docker ps -a --format '{{.ID}} {{.Names}}' | awk -v re="${RUNNERS#^}" '$2 ~ "^"re {print $1}')"
  [ -n "$ids" ] || return 0
  # shellcheck disable=SC2086
  docker stop -t 20 $ids >/dev/null 2>&1 || true
  # shellcheck disable=SC2086
  docker rm -f $ids >/dev/null 2>&1 || true
}

case "${1:-run}" in
  build) build ;;
  stop) stop_all ;;
  run)
    command -v gh >/dev/null
    gh api "repos/$KR_REPO" --jq .full_name >/dev/null
    trap 'trap - INT TERM; stop_all; kill 0; exit 0' INT TERM
    stop_all # containers of a previous run have no supervisor any more
    for s in $(seq 1 "$KR_MAIN_SLOTS"); do ensure_network "main-$s"; done
    for s in $(seq 1 "$KR_PR_SLOTS"); do ensure_network "pr-$s"; done
    # Numbers from 91 on: never the cache volume or network of a heavy slot.
    for s in $(seq 91 "$((90 + KR_LIGHT_SLOTS))"); do ensure_network "pr-$s"; done
    for s in $(seq 1 "$KR_MAIN_SLOTS"); do slot_loop main "$s" & done
    for s in $(seq 1 "$KR_PR_SLOTS"); do slot_loop pr "$s" & done
    for s in $(seq 91 "$((90 + KR_LIGHT_SLOTS))"); do slot_loop pr "$s" pr-light 2 3g & done
    watchdog &
    proxy_refresh &
    while true; do
      sleep 120
      drop_stale || true
    done &
    wait
    ;;
  *)
    echo "usage: $0 [run|build|stop]" >&2
    exit 2
    ;;
esac
