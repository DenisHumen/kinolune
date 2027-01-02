#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The way into the rescue and emergency modes (BUG-381) with the real systemd,
# sulogin, su and PAM of our base image in a throwaway privileged container, no
# VM needed: about a minute. The steps are in rescue_login.py.
#
#   distro/tests/rescue-login.sh [IMAGE]
#
# IMAGE: a built Server or Desktop image; its own files are tested then.
# Without it the files of this checkout are put into the base image.
# Not seen here: SELinux and the boot itself (vm-install.sh).
# ENGINE=docker|podman, NAME, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

IMAGE="${1:-}"
NAME="${NAME:-kinolune-rescue-test}"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Starting systemd of ${IMAGE:-the base image} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --network none \
    --cpus "${CPUS:-2}" --memory "${MEMORY:-2g}" --tmpfs /run --tmpfs /tmp \
    -v "${DISTRO_DIR}:/src/distro:ro" "${IMAGE:-${BASE_IMAGE}}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" bash -s "${IMAGE:+image}" <<'EOF'
set -euo pipefail
timeout 90 systemctl is-system-running --wait >/dev/null || true
if [[ "${1:-}" != image ]]; then
    cd /src/distro/rootfs
    install -D -m 0755 -t /usr/libexec/alpha usr/libexec/alpha/alpha-rescue-login usr/libexec/alpha/kinolune-{recovery,language,font}
    for m in rescue emergency; do
        install -D -m 0644 -t "/usr/lib/systemd/system/${m}.service.d" "usr/lib/systemd/system/${m}.service.d/50-kinolune.conf"
    done
fi
EOF
"${ENGINE}" exec -i "${NAME}" python3 -B /src/distro/tests/rescue_login.py
log "ALL CHECKS PASSED"
