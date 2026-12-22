#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Network integration tests (CI-012): the shared pa-vfs contract suite
# (pa_vfs::contract) against real servers in Docker, optionally on a
# degraded network. One backend per call; each backend's own script starts
# its servers, seeds the fixture, runs the suite and removes everything:
#
#   smb     core/crates/pa-vfs-smb/tests/servers/run.sh     Samba: SMB 3.1.1, 2.0.2, signing, encryption
#   webdav  core/crates/pa-vfs-webdav/tests/servers/run.sh  nginx, Apache, rclone serve, Nextcloud
#   sftp    core/crates/pa-vfs-sftp/tests/servers/run.sh    OpenSSH
#   ftp     core/crates/pa-vfs-ftp/tests/servers/run.sh     vsftpd: FTP, explicit and implicit FTPS
#   nfs     core/crates/pa-vfs-nfs/tests/servers/run.sh     NFS-Ganesha and the kernel's nfsd, NFSv3 and NFSv4
#
#   tools/qa/net-integration/run.sh [--network PROFILE] BACKEND [cargo test args]
#
# Arguments after BACKEND go to `cargo test` as in the backend scripts, e.g.
# `run.sh smb -- --test-threads=1` or `run.sh ftp -- plain::`.
#
# PROFILE (default clean) is one of:
#   clean  no shaping
#   wifi   delay 30ms 5ms loss 1%                  home Wi-Fi
#   bad    delay 120ms 30ms loss 3% rate 8mbit      a weak link far from the router
# With a profile other than clean every server container gets that netem on
# its egress (tools/qa/net-integration/netem.sh) after it is ready and
# before the suite starts, so every read goes over the shaped link.
#
# Compose projects are named pa-test-net-<backend>-<profile> (override with
# PA_COMPOSE_PROJECT); the backends' fixed ports allow one run per backend
# at a time on a machine. Needs Docker with the compose plugin, cargo,
# curl and openssl.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"

usage() {
    sed -n '/^#   tools/,/^#   bad/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

profile=clean
while [ $# -gt 0 ]; do
    case "$1" in
        --network) profile="${2:?}"; shift 2 ;;
        --network=*) profile="${1#*=}"; shift ;;
        -h|--help) usage ;;
        *) break ;;
    esac
done
backend="${1:-}"
[ -n "$backend" ] || usage
shift

case "$profile" in
    clean) netem="" ;;
    wifi) netem="delay 30ms 5ms loss 1%" ;;
    bad) netem="delay 120ms 30ms loss 3% rate 8mbit" ;;
    *) echo "unknown network profile: $profile" >&2; usage ;;
esac

# Tests left out here:
# - SMB throughput (stream_*): the NET-003/NET-021 Mbit/s targets are
#   measured on the build server (tests/servers/bench.sh); a shared runner
#   is too noisy for them, and on a shaped link 192 MiB take minutes.
#   stream_lan (no target, SHA-256 of 192 MiB) stays on the clean network.
skip=()
case "$backend" in
    smb)
        skip=(--skip stream_bench --skip stream_wifi_netem_80_mbit)
        [ "$profile" = clean ] || skip+=(--skip stream_lan)
        ;;
    webdav|sftp|ftp|nfs) ;;
    *) echo "unknown backend: $backend" >&2; usage ;;
esac

project="${PA_COMPOSE_PROJECT:-pa-test-net-$backend-$profile}"
export PA_COMPOSE_PROJECT="$project" PA_SMB_COMPOSE_PROJECT="$project"
export PA_NETEM="$netem"

echo "== $backend on the $profile network${netem:+ ($netem)}, compose project $project" >&2
args=("$@")
if [ ${#skip[@]} -gt 0 ]; then
    # `cargo test -- <filters>`: add the skips after the caller's arguments.
    if printf '%s\n' "${args[@]}" | grep -qx -- '--'; then
        args+=("${skip[@]}")
    else
        args+=(-- "${skip[@]}")
    fi
fi
exec "$repo/core/crates/pa-vfs-$backend/tests/servers/run.sh" "${args[@]}"
