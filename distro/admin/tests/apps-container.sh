#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Apps in containers (DIST-050): the real helper behind its socket with its sandbox,
# systemd, Podman with Quadlet, nftables and two pools on real btrfs, in a container:
#
#   distro/admin/tests/apps-container.sh       # ~10 min, 6 GB, downloads images
#
# tests/apps_check.py asks the helper as the web daemon does: an app of the catalog, an
# own Compose file, what an app may see and reach, an update that fails and comes back,
# a move to the other pool, a restart, a removal and the data that stays; then
# tests/moves_check.py: a container that writes while its folders are moved and put back.
# KNOWN=1: tests/apps_known.py instead, the Compose files of ten well-known projects
# are started as they are (~20 min, 15 GB of downloads; each goes away before the next).
# SELinux and the real image are only in the VM.
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-apps-test}"
# Only the loop devices of this container go: the kernel shares them with the host.
cleanup() {
    "${ENGINE}" exec "${NAME}" sh -c 'systemctl stop "kinolune-app-*"; for p in one two; do umount -l /var/srv/pools/$p; losetup -d "$(cat /var/lab/$p.dev)"; done' >/dev/null 2>&1 || true
    "${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
}
cleanup
[[ "${KEEP:-0}" == 1 ]] || trap cleanup EXIT

log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp:exec -v /var/lab -v /var/lib/containers \
    -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
# What docker starts here stands in the topmost cgroup; while anybody does,
# systemd cannot hand limits down, and Podman finds no "memory" and "pids".
for _ in $(seq 1 60); do [[ ! -d /sys/fs/cgroup/init.scope ]] || break; sleep 1; done # a busy host
echo $$ > /sys/fs/cgroup/init.scope/cgroup.procs
timeout 60 systemctl is-system-running --wait >/dev/null || true
dnf -y -q install --setopt=install_weak_deps=False golang gcc pam-devel python3 btrfs-progs samba podman crun netavark aardvark-dns nftables iproute curl >/dev/null
# The machine of the test shares its few inotify instances with all others.
# aardvark-dns (names inside the networks) ends when it gets none; it only
# watches resolv.conf with it. Kinolune OS has a higher limit (sysctl.d).
cat > /tmp/inotify.c <<'C'
#include <sys/eventfd.h>
int inotify_init1(int flags) { return eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC); }
int inotify_add_watch(int fd, const char *path, unsigned mask) { return 1; }
C
gcc -shared -fPIC -o /usr/lib64/inotify-stub.so /tmp/inotify.c
mv /usr/libexec/podman/aardvark-dns /usr/libexec/podman/aardvark-dns.real
printf '#!/bin/sh\nLD_PRELOAD=/usr/lib64/inotify-stub.so exec /usr/libexec/podman/aardvark-dns.real "$@"\n' > /usr/libexec/podman/aardvark-dns
chmod 755 /usr/libexec/podman/aardvark-dns
export GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly" GOCACHE=/var/lab/gocache GOPATH=/var/lab/gopath
cp -a /src/distro/admin /var/lab/admin
cp -a /src/distro/i18n /var/lab/i18n
mkdir -p /usr/libexec/alpha
(cd /var/lab/admin && CGO_ENABLED=1 go build -tags pam -o /usr/libexec/alpha/alpha-admin-priv ./cmd/alpha-admin-priv)
(cd /var/lab/admin && go build -o /var/lab/make-app tests/make_app.go)
rm -rf /var/lab/gocache
src=/src/distro/rootfs
install -m 0644 "${src}/etc/pam.d/alpha-admin" /etc/pam.d/alpha-admin
install -D -m 0644 "${src}/usr/share/alpha/apps.nft" /usr/share/alpha/apps.nft
install -D -m 0644 "${src}/usr/share/alpha/containers/apps-policy.json" /usr/share/alpha/containers/apps-policy.json
# As on a signed system: nothing but Kinolune OS may be fetched.
echo '{"default":[{"type":"reject"}],"transports":{"containers-storage":{"":[{"type":"insecureAcceptAnything"}]}}}' > /etc/containers/policy.json
install -D -m 0644 "${src}/etc/samba/smb.conf" /etc/samba/smb.conf
install -d /etc/samba/smb.conf.d
systemd-sysusers "${src}/usr/lib/sysusers.d/alpha.conf" "${src}/usr/lib/sysusers.d/alpha-admin.conf"
cp "${src}/usr/lib/tmpfiles.d/alpha.conf" /usr/lib/tmpfiles.d/alpha.conf
systemd-tmpfiles --create 2>/dev/null || true
useradd -m -G wheel anna
echo 'anna:Anna-pass-1' | chpasswd
useradd -M -s /usr/sbin/nologin -G alpha-users petro
cp "${src}"/usr/lib/systemd/system/alpha-admin-{apps,storage}{.socket,@.service} "${src}"/usr/lib/systemd/system/alpha-apps{,-firewall}.service /etc/systemd/system/

for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
mount --make-rshared / # as systemd does on a machine
for p in one two; do
    truncate -s 6G "/var/lab/${p}.img"
    mkfs.btrfs -q -f "/var/lab/${p}.img"
    dev="$(losetup -f --show "/var/lab/${p}.img")"
    echo "${dev}" > "/var/lab/${p}.dev"
    printf '[Mount]\nWhat=%s\nWhere=/var/srv/pools/%s\nOptions=subvolid=5,noatime,nosuid,nodev\n' "${dev}" "${p}" > "/etc/systemd/system/var-srv-pools-${p}.mount"
done
systemctl daemon-reload
# By hand, not by the units: without udev (a busy host) they would wait for the devices.
for p in one two; do
    mkdir -p "/var/srv/pools/${p}"
    mount -o subvolid=5,noatime,nosuid,nodev "$(cat "/var/lab/${p}.dev")" "/var/srv/pools/${p}"
done
for p in one two; do
    for sv in media photos shares; do
        btrfs -q subvolume create "/var/srv/pools/${p}/${sv}"
        chgrp alpha-users "/var/srv/pools/${p}/${sv}"; chmod 2775 "/var/srv/pools/${p}/${sv}"
    done
done
systemctl start alpha-admin-apps.socket alpha-admin-storage.socket
/usr/libexec/alpha/alpha-admin-priv render-samba
systemctl start smb.service
EOS
log "The helper and two pools are up; running checks"
"${ENGINE}" exec -e ONLY="${ONLY:-}" "${NAME}" sh -c 'echo $$ > /sys/fs/cgroup/init.scope/cgroup.procs; exec python3 -B "$1"' sh \
    "/src/distro/admin/tests/$([[ "${KNOWN:-0}" == 1 ]] && echo apps_known.py || echo apps_check.py)"
if [[ "${KNOWN:-0}" != 1 ]]; then
    log "Folders that move under a running container"
    "${ENGINE}" exec "${NAME}" sh -c 'echo $$ > /sys/fs/cgroup/init.scope/cgroup.procs; exec python3 -B /src/distro/admin/tests/moves_check.py'
fi
log "ALL CHECKS PASSED"
