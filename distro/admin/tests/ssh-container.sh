#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SSH keys from the web control (DIST-067) with the real sshd and our settings
# of it, in a throwaway container:
#
#   distro/admin/tests/ssh-container.sh
#
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-alpha-admin-ssh-test}"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true' EXIT
log "Starting ${BASE_IMAGE%%@*} container ${NAME}"
"${ENGINE}" run -d --name "${NAME}" -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" sleep infinity >/dev/null
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOF'
set -euo pipefail
dnf -y -q install --setopt=install_weak_deps=False golang gcc pam-devel passwd openssh-clients >/dev/null
mkdir -p /lab /usr/libexec/alpha /var/home /run/sshd
cp -a /src/distro/admin /src/distro/i18n /lab/
cp /src/distro/rootfs/etc/ssh/sshd_config.d/40-kinolune.conf /etc/ssh/sshd_config.d/
cp /src/distro/rootfs/etc/pam.d/alpha-admin /etc/pam.d/
cd /lab/admin
GOCACHE=/lab/cache GOPATH=/lab/go GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly -buildvcs=false" \
    CGO_ENABLED=1 go build -tags pam -o /usr/libexec/alpha/alpha-admin-priv ./cmd/alpha-admin-priv
ssh-keygen -A >/dev/null
/usr/sbin/sshd -p 2222
python3 -u tests/ssh_check.py
EOF
log "ALL CHECKS PASSED"
