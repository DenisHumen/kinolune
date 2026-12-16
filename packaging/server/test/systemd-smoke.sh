#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Smoke test of packaging/server/systemd (SRV-018): boots systemd in a
# Debian container, installs the unit and the sysusers file as the README
# says, runs `systemctl start kinolune-server` and waits for /health.
#
#   packaging/server/test/systemd-smoke.sh <alpha-media binary> [name-prefix]
#
# A folder kinolune-server next to the binary (the release archive) goes to
# /usr/local/lib, where the program looks for its libraries.
#
# Needs Docker. Everything it creates is named <name-prefix>-* (default
# kinolune-systemd-smoke) and is removed at the end.
set -euo pipefail

bin=${1:?usage: systemd-smoke.sh <alpha-media binary> [name-prefix]}
prefix=${2:-kinolune-systemd-smoke}
here=$(cd "$(dirname "$0")/.." && pwd)
image="$prefix:latest"
ctr="$prefix"
port=${SMOKE_PORT:-18488}

work=$(mktemp -d)
cleanup() {
    [[ -n ${KEEP:-} ]] || docker rm -f "$ctr" >/dev/null 2>&1 || true
    docker rmi "$image" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

cp "$bin" "$work/alpha-media"
mkdir -p "$work/kinolune-server"
[[ ! -d "$(dirname "$bin")/kinolune-server" ]] || cp -R "$(dirname "$bin")/kinolune-server/." "$work/kinolune-server/"
cp "$here/systemd/kinolune-server.service" "$here/systemd/kinolune-server.sysusers" "$work/"
cat > "$work/Dockerfile" <<'DOCKERFILE'
FROM debian:trixie-slim
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends systemd systemd-sysv curl ca-certificates >/dev/null \
 && rm -rf /var/lib/apt/lists/*
COPY alpha-media kinolune-server.service kinolune-server.sysusers /tmp/pkg/
# The install steps from the unit's header.
COPY kinolune-server /usr/local/lib/kinolune-server
RUN install -m 0755 /tmp/pkg/alpha-media /usr/local/bin/alpha-media \
 && install -m 0644 /tmp/pkg/kinolune-server.service /etc/systemd/system/ \
 && install -D -m 0644 /tmp/pkg/kinolune-server.sysusers /etc/sysusers.d/kinolune-server.conf \
 && systemd-sysusers
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
DOCKERFILE
docker build -q -t "$image" "$work" >/dev/null || docker build --progress=plain -t "$image" "$work"

# Privileged: systemd needs a writable cgroup tree, and the unit's sandboxing
# (namespaces, seccomp) is applied by this inner systemd. The cgroup namespace
# stays private, so nothing leaks to the host's systemd.
docker run -d --name "$ctr" --privileged --cgroupns=private --tmpfs /run --tmpfs /run/lock \
    "$image" >/dev/null
for _ in $(seq 1 30); do
    state=$(docker exec "$ctr" systemctl is-system-running 2>/dev/null || true)
    [[ $state == running || $state == degraded ]] && break
    sleep 1
done

docker exec "$ctr" sh -c "mkdir -p /etc/kinolune-server && echo ALPHA_MEDIA_LISTEN=127.0.0.1:$port > /etc/kinolune-server/env"
docker exec "$ctr" systemctl start kinolune-server
ok=
for _ in $(seq 1 20); do
    if docker exec "$ctr" curl -fsk "https://127.0.0.1:$port/health"; then ok=1; echo; break; fi
    sleep 1
done
docker exec "$ctr" systemctl --no-pager status kinolune-server | head -n 12 || true
docker exec "$ctr" sh -c 'stat -c "%U:%G %a %n" /var/lib/kinolune-server; id kinolune-server; pid=$(systemctl show -P MainPID kinolune-server); stat -c "process owner: %U" /proc/$pid'
docker exec "$ctr" systemctl stop kinolune-server
[[ -n $ok ]] || { echo "FAIL: /health did not answer" >&2; docker exec "$ctr" journalctl -u kinolune-server --no-pager | tail -n 30 >&2; exit 1; }
echo "OK: systemctl start brought the server up"
