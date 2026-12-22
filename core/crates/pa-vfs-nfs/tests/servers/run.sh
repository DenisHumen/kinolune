#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Runs the pa-vfs contract suite against NFS servers in Docker (NET-005):
# NFS-Ganesha over NFSv3 and NFSv4, and the Linux kernel server where its
# module is there. Needs Docker with the compose plugin and cargo. Extra
# arguments go to `cargo test`. PA_COMPOSE_PROJECT (default pa-nfs-contract)
# names the containers; PA_NFS_KERNEL=1 demands the kernel server, 0 leaves
# it out, unset takes it when the module is loaded.
#
#   core/crates/pa-vfs-nfs/tests/servers/run.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../../../.." && pwd)"
work="$(mktemp -d)"
export PA_NFS_DATA="$work/data"
project="${PA_COMPOSE_PROJECT:-pa-nfs-contract}"
compose=(docker compose -p "$project" -f "$here/docker-compose.yml")

cleanup() {
    # -v: the anonymous volume with the exported tree.
    "${compose[@]}" --profile kernel down -v --remove-orphans >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

# Fixture in /srv/media/контракт next to unrelated data.
mkdir -p "$work/data"
cargo run -q -p pa-vfs-nfs --example write_fixture -- "$work/data/контракт"
echo x >"$work/data/other.txt"
chmod -R a+rX "$work"

services=(ganesha)
if [ "${PA_NFS_KERNEL:-}" != 0 ]; then
    if [ "${PA_NFS_KERNEL:-}" = 1 ] || docker run --rm debian:trixie-slim \
        sh -c 'grep -qw nfsd /proc/filesystems'; then
        services+=(kernel)
    else
        echo "no nfsd in the kernel (sudo modprobe nfsd): only NFS-Ganesha" >&2
    fi
fi
"${compose[@]}" --profile kernel up -d --quiet-pull "${services[@]}"

for svc in "${services[@]}"; do
    port=18649
    [ "$svc" = kernel ] && port=18659
    for i in $(seq 1 180); do
        if "${compose[@]}" exec -T "$svc" bash -c \
            "test -e /run/pa-ready && : </dev/tcp/127.0.0.1/$port" >/dev/null 2>&1; then
            break
        fi
        if [ "$i" = 180 ]; then
            echo "timeout waiting for $svc" >&2
            "${compose[@]}" logs --tail 50 "$svc" >&2
            exit 1
        fi
        sleep 1
    done
done

# Degraded network (CI-012): tools/qa/net-integration/netem.sh shapes the
# servers' egress when PA_NETEM is set, and does nothing otherwise.
"$repo/tools/qa/net-integration/netem.sh" "$project"

# NFS port : MOUNT port, NFS port : port mapper
export PA_NFS_GANESHA=18649:18648
filter=()
if [[ " ${services[*]} " = *" kernel "* ]]; then
    export PA_NFS_KERNEL_SERVER=18659:18612
else
    filter=(--skip kernel_)
fi
args=("$@")
if [ ${#filter[@]} -gt 0 ]; then
    if [ ${#args[@]} -gt 0 ] && printf '%s\n' "${args[@]}" | grep -qx -- '--'; then
        args+=("${filter[@]}")
    else
        args+=(-- "${filter[@]}")
    fi
fi
cargo test -p pa-vfs-nfs --features server-tests --test contract_servers "${args[@]}"
