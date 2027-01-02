# SPDX-License-Identifier: MPL-2.0
# Shared helpers for distro/ scripts. Source it, do not execute it.

DISTRO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-${DISTRO_DIR}/.work}"

# Container engine: podman if present, otherwise docker. Override with ENGINE=...
ENGINE="${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}"

# Pinned base image (keep in sync with the ARG in distro/Containerfile).
BASE_IMAGE="$(sed -n 's/^ARG BASE_IMAGE=//p' "${DISTRO_DIR}/Containerfile")"

# Local throwaway registry used by the VM tests (the VM reaches the host as 10.0.2.2).
REGISTRY_PORT="${REGISTRY_PORT:-5000}"
REGISTRY_NAME="${REGISTRY_NAME:-alpha-os-registry}"

# VM limits: the build machine is shared, keep them small.
VM_CPUS="${VM_CPUS:-2}"
VM_MEM_MB="${VM_MEM_MB:-3072}"
VM_SSH_PORT="${VM_SSH_PORT:-22522}"
VM_DISK_SIZE="${VM_DISK_SIZE:-12G}"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# The media server (DIST-019) is built from the Cargo workspace of this
# repository: stage only what it needs (tracked and new files, the same set as
# packaging/server/Dockerfile.dockerignore) as the "media-src" build context
# of distro/Containerfile, in ${MEDIA_SRC}.
MEDIA_SRC="${WORK_DIR}/media-src"
stage_media_src() {
    local repo
    repo="$(cd "${DISTRO_DIR}/.." && pwd)"
    rm -rf "${MEDIA_SRC}"
    mkdir -p "${MEDIA_SRC}"
    git -C "${repo}" ls-files -z --cached --others --exclude-standard -- \
            Cargo.toml Cargo.lock rust-toolchain.toml core distro/notify server tools \
        | grep -zv -e '^tools/recognition-eval/external/' -e '/target/' -e '^tools/ffmpeg/\(\.cache\|build\|out\)/' \
        | (cd "${repo}" && tar --null -T - -cf -) | tar -xf - -C "${MEDIA_SRC}"
    [[ -f "${MEDIA_SRC}/server/Cargo.toml" ]] || die "media server sources were not staged"
}

# notify_binary FILE: alpha-notify (distro/notify) for the tests in containers: ALPHA_NOTIFY when it
# is built already, otherwise built here or, without cargo, in the base image.
notify_binary() {
    local repo
    repo="$(cd "${DISTRO_DIR}/.." && pwd)"
    if [[ -z "${ALPHA_NOTIFY:-}" ]] && command -v cargo >/dev/null; then
        (cd "${repo}" && cargo build --locked --release -p alpha-notify >&2)
        ALPHA_NOTIFY="${CARGO_TARGET_DIR:-${repo}/target}/release/alpha-notify"
    fi
    if [[ -n "${ALPHA_NOTIFY:-}" ]]; then
        install -D -m 0755 "${ALPHA_NOTIFY}" "$1"
        return
    fi
    stage_media_src
    mkdir -p "$(dirname "$1")"
    "${ENGINE}" run --rm --name "${NAME:-kinolune-notify}-build" -v "${MEDIA_SRC}:/src:ro" -w /src -e CARGO_TARGET_DIR=/tmp/target -e CARGO_HOME=/tmp/cargo "${BASE_IMAGE}" bash -c \
        'dnf -y -q install --setopt=install_weak_deps=False rust cargo gcc >/dev/null && cargo build --locked --release -p alpha-notify >&2 && cat /tmp/target/release/alpha-notify' > "$1"
    chmod 0755 "$1"
}
