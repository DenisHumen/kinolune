#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The server's address (DIST-039) against the real NetworkManager, polkit and
# systemd-resolved of our base image, in a throwaway privileged container:
# alpha-admin runs with its own unit and is asked through its API. The other
# end of the cable is a network namespace with a router, DHCP and DNS.
#
#   distro/admin/tests/address-container.sh       # ~5 min
#
# The steps are in address_container.py. The same on a real system, with power
# cuts: distro/console/tests/vm-console-e2e.sh. ENGINE=docker|podman, NAME,
# KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-address-test}"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Building alpha-admin"
out="$(mktemp -d)"
"${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -w /src/distro/admin docker.io/library/golang:1.26 sh -c '
    (apt-get update -qq && apt-get install -y -qq libpam0g-dev >/dev/null
     CGO_ENABLED=0 go build -buildvcs=false -o /out/alpha-admin ./cmd/alpha-admin
     go build -buildvcs=false -tags pam -o /out/alpha-admin-auth ./cmd/alpha-admin-auth) >&2 && tar -C /out -cf - .' > "${out}/built.tar"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp \
    -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" sh -c 'mkdir -p /opt/built && tar -C /opt/built -xf -' < "${out}/built.tar"
rm -r "${out}"
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
timeout 60 systemctl is-system-running --wait >/dev/null || true
rootfs=/src/distro/rootfs units=/usr/lib/systemd/system
install -D -m 0755 -t /usr/libexec/alpha /opt/built/alpha-admin /opt/built/alpha-admin-auth
install -m 0644 "${rootfs}"${units}/alpha-admin{.service,-console.socket,-auth.socket,-auth@.service} ${units}/
install -m 0644 "${rootfs}/etc/pam.d/alpha-admin" /etc/pam.d/
systemd-sysusers "${rootfs}"/usr/lib/sysusers.d/{alpha,alpha-admin}.conf
install -m 0644 "${rootfs}/usr/share/polkit-1/rules.d/50-alpha-admin.rules" /usr/share/polkit-1/rules.d/
systemctl daemon-reload
systemctl restart polkit.service NetworkManager.service
systemctl enable --now alpha-admin-auth.socket alpha-admin-console.socket alpha-admin.service
useradd -m -G wheel anna && echo 'anna:Address-pass-1' | chpasswd
EOS
"${ENGINE}" exec -i "${NAME}" python3 -B /src/distro/admin/tests/address_container.py
log "ALL CHECKS PASSED"
