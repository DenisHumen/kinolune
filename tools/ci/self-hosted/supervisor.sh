#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Supervisor of the ephemeral self-hosted runners (ADR-0196). Keeps
# KR_SLOTS runner containers alive: each slot fetches a fresh short-lived
# registration token, starts one container (one job, --ephemeral), waits for
# it to exit and starts the next one. Meant to run as a systemd --user
# service (kinolune-runner.service); `supervisor.sh build` builds the images,
# `supervisor.sh stop` removes our containers.
#
# Settings (environment, or the file in KR_ENV_FILE):
#   KR_REPO        owner/repo                      (DenisHumen/kinolune)
#   KR_LABELS      extra runner labels             (kinolune-175)
#   KR_SLOTS       parallel runners                (3)
#   KR_CPUSET      CPUs shared by all runners      (16-31: 16 threads total)
#   KR_MEMORY      memory cap per runner           (16g)
#   KR_CACHE_MAX_GB cache volume size guard        (80)
#   GH_CONFIG_DIR  gh config with a token that may create registration tokens
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
[ -n "${KR_ENV_FILE:-}" ] && [ -f "$KR_ENV_FILE" ] && . "$KR_ENV_FILE"

KR_REPO="${KR_REPO:-DenisHumen/kinolune}"
KR_LABELS="${KR_LABELS:-kinolune-175}"
KR_SLOTS="${KR_SLOTS:-3}"
KR_CPUSET="${KR_CPUSET:-16-31}"
KR_MEMORY="${KR_MEMORY:-16g}"
KR_CACHE_MAX_GB="${KR_CACHE_MAX_GB:-80}"
IMAGE="kinolune-runner:local"
PROXY_IMAGE="kinolune-runner-proxy:local"
NET_INT="kinolune-runner-int"
NET_OUT="kinolune-runner-egress"
PROXY="kinolune-runner-proxy"

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }

build() {
  docker build --pull -t "$IMAGE" "$here"
  docker build --pull -t "$PROXY_IMAGE" "$here/proxy"
}

ensure_network() {
  # Internal network without a gateway address on the host bridge: no route
  # to the LAN, the internet or the host itself; only the proxy is reachable.
  docker network inspect "$NET_INT" >/dev/null 2>&1 \
    || docker network create --internal \
         -o com.docker.network.bridge.inhibit_ipv4=true \
         --label kinolune-runner=1 "$NET_INT" >/dev/null
  docker network inspect "$NET_OUT" >/dev/null 2>&1 \
    || docker network create --label kinolune-runner=1 "$NET_OUT" >/dev/null
  if ! docker container inspect -f '{{.State.Running}}' "$PROXY" 2>/dev/null | grep -q true; then
    docker rm -f "$PROXY" >/dev/null 2>&1 || true
    docker run -d --name "$PROXY" --restart unless-stopped \
      --network "$NET_OUT" --cpus 2 --memory 512m --pids-limit 512 \
      --cap-drop ALL --security-opt no-new-privileges \
      --label kinolune-runner=1 "$PROXY_IMAGE" >/dev/null
    docker network connect "$NET_INT" "$PROXY"
  fi
}

reg_token() {
  gh api -X POST "repos/$KR_REPO/actions/runners/registration-token" --jq .token
}

# Offline registrations left by killed containers (a service restart, a
# reboot): GitHub keeps them until deleted. Names of running containers are
# never touched.
drop_stale() {
  local live
  live="$(docker ps --format '{{.Names}}' --filter 'name=^kinolune-runner-[0-9]+-')"
  gh api "repos/$KR_REPO/actions/runners?per_page=100" \
    --jq '.runners[] | select(.status=="offline" and (.name|startswith("kinolune-runner-"))) | "\(.id) \(.name)"' \
    | while read -r id name; do
        grep -qx "$name" <<<"$live" && continue
        gh api -X DELETE "repos/$KR_REPO/actions/runners/$id" >/dev/null 2>&1 \
          && log "deregistered stale $name"
      done
}

slot_loop() {
  local slot="$1" name token
  while true; do
    ensure_network
    if ! token="$(reg_token)" || [ -z "$token" ]; then
      log "slot $slot: no registration token, retry in 60 s"; sleep 60; continue
    fi
    name="kinolune-runner-$slot-$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    log "slot $slot: start $name"
    # Token goes to the container only through its environment at start.
    KR_REG_TOKEN="$token" docker run --rm --name "$name" \
      --label kinolune-runner=1 \
      --network "$NET_INT" \
      --cpus 16 --cpuset-cpus "$KR_CPUSET" --cpu-shares 512 \
      --memory "$KR_MEMORY" --memory-swap "$KR_MEMORY" --pids-limit 16384 \
      --cap-drop ALL --security-opt no-new-privileges \
      -v "kinolune-runner-cache-$slot:/home/runner/cache" \
      -e KR_REG_TOKEN \
      -e KR_REPO_URL="https://github.com/$KR_REPO" \
      -e KR_RUNNER_NAME="$name" -e KR_LABELS="$KR_LABELS" \
      -e KR_CACHE_MAX_GB="$KR_CACHE_MAX_GB" \
      -e http_proxy="http://$PROXY:3128" -e https_proxy="http://$PROXY:3128" \
      -e HTTP_PROXY="http://$PROXY:3128" -e HTTPS_PROXY="http://$PROXY:3128" \
      -e no_proxy="localhost,127.0.0.1" -e NO_PROXY="localhost,127.0.0.1" \
      "$IMAGE" 2>&1 | grep --line-buffered -vE '^\[(RUNNER|WORKER) ' | sed -u "s/^/[$slot] /" || log "slot $slot: $name exited with error"
    unset token
    sleep 5
  done
}

# SIGTERM first so a runner closes its GitHub session, then remove.
stop_all() {
  docker ps -q --filter 'name=^kinolune-runner-[0-9]+-' | xargs -r docker stop -t 20 >/dev/null
  docker ps -aq --filter 'name=^kinolune-runner-[0-9]+-' | xargs -r docker rm -f >/dev/null
}

case "${1:-run}" in
  build) build ;;
  stop) stop_all ;;
  run)
    command -v gh >/dev/null && gh api "repos/$KR_REPO" --jq .full_name >/dev/null
    trap 'trap - INT TERM; stop_all; kill 0; exit 0' INT TERM
    stop_all   # containers of a previous run have no supervisor any more
    ensure_network
    for s in $(seq 1 "$KR_SLOTS"); do slot_loop "$s" & done
    while true; do sleep 120; drop_stale || true; done &
    wait ;;
  *) echo "usage: $0 [run|build|stop]" >&2; exit 2 ;;
esac
