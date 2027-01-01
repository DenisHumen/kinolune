#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A power cut (DIST-076) with a real driver of NUT: a made-up UPS that speaks
# the Megatec protocol on a serial line, in a throwaway container:
#
#   distro/admin/tests/ups-container.sh
#
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-alpha-admin-ups-test}"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true' EXIT
log "Starting ${BASE_IMAGE%%@*} container ${NAME}"
"${ENGINE}" run -d --name "${NAME}" -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" sleep infinity >/dev/null
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOF'
set -euo pipefail
dnf -y -q install --setopt=install_weak_deps=False golang gcc pam-devel nut >/dev/null
mkdir -p /lab /usr/libexec/alpha
cp -a /src/distro/admin /src/distro/i18n /lab/
cd /lab/admin
GOCACHE=/lab/cache GOPATH=/lab/go GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly -buildvcs=false" go build -o /usr/libexec/alpha/alpha-admin-priv ./cmd/alpha-admin-priv
python3 -u tests/ups_check.py /src/distro/rootfs
EOF
log "ALL CHECKS PASSED"
