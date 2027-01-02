#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The server's own screen (DIST-039) with the real systemd, agetty and login of
# our base image in a throwaway privileged container, no VM needed: the
# management and the ordinary log-in take turns, a broken program or a stopped
# alpha-admin leads to the log-in, the rescue mode is not disturbed.
#
#   distro/console/tests/screen-container.sh
#
# The screen is a pseudo-terminal in the place of /dev/tty1 of the container;
# the steps are in screen_container.py. The same on a real screen:
# vm-console-e2e.sh. ENGINE=docker|podman, NAME, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-screen-test}"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Building alpha-admin, kinolune-console and its texts"
out="$(mktemp -d)"
"${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -w /src/distro -e CGO_ENABLED=0 \
    docker.io/library/golang:1.26 sh -c '(cd admin && go build -buildvcs=false -o /out/alpha-admin ./cmd/alpha-admin &&
        cd ../console && go build -buildvcs=false -o /out/kinolune-console ./cmd/kinolune-console &&
        go run -buildvcs=false ./cmd/screen-texts /out/screen) >&2 && tar -C /out -cf - .' > "${out}/built.tar"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp \
    -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" sh -c 'mkdir -p /opt/built && tar -C /opt/built -xf -' < "${out}/built.tar"
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOF'
set -euo pipefail
timeout 60 systemctl is-system-running --wait >/dev/null || true
rootfs=/src/distro/rootfs units=/usr/lib/systemd/system
install -D -m 0755 -t /usr/libexec/alpha /opt/built/alpha-admin "${rootfs}"/usr/libexec/alpha/kinolune-{screen,language,font}
install -m 0755 /opt/built/kinolune-console /usr/bin/kinolune-console
ln -sf kinolune-console /usr/bin/menu
mkdir -p /usr/share/kinolune-os && cp -r /opt/built/screen /usr/share/kinolune-os/
install -m 0644 "${rootfs}"${units}/alpha-admin{.service,-console.socket} "${rootfs}"${units}/kinolune-{console,login,screen-free}@.service ${units}/
for u in getty kmsconvt; do
    install -D -m 0644 -t "${units}/${u}@tty1.service.d" "${rootfs}${units}/${u}@tty1.service.d/50-kinolune.conf"
done
install -m 0644 "${rootfs}/usr/lib/systemd/system-preset/40-alpha.preset" /usr/lib/systemd/system-preset/
install -m 0644 "${rootfs}/etc/profile.d/zz-kinolune-menu.sh" /etc/profile.d/
systemd-sysusers "${rootfs}"/usr/lib/sysusers.d/{alpha,alpha-admin,kinolune-console}.conf
# The kernel is the one of the host: its console stays as it is. The audit id
# of a log-in cannot be set in a container.
ln -sf true /usr/bin/dmesg
ln -sf true /usr/bin/setfont
sed -i '/pam_loginuid/d' /etc/pam.d/login
printf 'LANG=en_US.UTF-8\n' > /etc/locale.conf
useradd -m anna && echo 'anna:Screen-pass-1' | chpasswd
# Only containers have it; its /dev/console is the same screen here.
systemctl mask --now console-getty.service
systemctl daemon-reload
systemctl enable --now alpha-admin.service
EOF
"${ENGINE}" exec -i "${NAME}" python3 -B /src/distro/console/tests/screen_container.py
log "ALL CHECKS PASSED"
