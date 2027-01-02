#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Build the Kinolune OS installer ISO (DIST-007):
#   distro/scripts/build-iso.sh [--desktop] [OUT_DIR]   # default OUT_DIR: distro/.work/iso
#
# --desktop puts the Desktop edition on the medium (DIST-042); without it, Server.
#
#   1. the OS image (distro/Containerfile) - the "payload" installed from the ISO offline;
#      skipped when PAYLOAD_IMAGE names an image already in the storage (CI: rechunked);
#   2. the live installer image (distro/installer/Containerfile);
#   3. image-builder generic-iso with --bootc-installer-payload-ref: the payload lands in
#      the ISO's containers-storage under PAYLOAD_TARGET, the ref alpha-installer installs
#      from (image.source = containers-storage:<image.target>) and that the installed
#      system then tracks in the registry;
#   4. size check: the ISO must stay below MAX_ISO_BYTES (GitHub Releases: < 2 GiB a file;
#      Desktop is bigger than that, its size is only noted up to 3.9 GiB).
#
# Everything runs in one privileged Fedora helper container with podman and image-builder,
# so the host needs only docker or rootful podman (no image-builder, no sudo on the host).
# Its storage, caches and /var/tmp are host directories: overlayfs (podman, buildah) cannot
# use the helper's own overlay root as an upper layer.
# Output: kinolune-os-<VERSION>-x86_64.iso (kinolune-os-desktop-... for Desktop), .sha256, iso-info.txt (sizes, squashfs) and
# -packages.tsv, every package inside with its source package (BUG-388).
#
# Env: VERSION          version written into the images (default 0.0.0-dev.<timestamp>);
#      PAYLOAD_TARGET   registry ref the installed system follows
#                       (default ghcr.io/denishumen/alpha-os:stable, Desktop:
#                       ghcr.io/denishumen/alpha-os-desktop:stable);
#      PAYLOAD_IMAGE    use this image from ISO_STORAGE instead of building one;
#      ISO_STORAGE      host dir used as the helper's /var/lib/containers/storage
#                       (default distro/.work/iso-storage; CI: /var/lib/containers/storage);
#      ISO_HELPER_NAME  name of the helper container (default alpha-os-iso);
#      MAX_ISO_BYTES    size limit (default 1.9 GiB, Desktop 3.9 GiB);
#      APP_RPM, KINOLUNE_VERSION, KINOLUNE_CHANNEL, KINOLUNE_FLATHUB  the app and the store of Desktop, as in build-image.sh;
#      KINOLUNE_ACCOUNT_URL  the sign-in of the media server, without it there is none;
#      PA_TMDB_API_KEY  the key of the media server, without it there are no posters;
#      ALPHA_SIGNATURE_POLICY, ALPHA_IMAGE_REPO  passed to the OS build (see Containerfile);
#      KEEP=1           leave the helper container running (faster rebuilds).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

EDITION=server
if [[ "${1:-}" == --desktop ]]; then
    EDITION=desktop
    shift
fi
[[ "${1:-}" != -* ]] || die "unknown option $1"
GITHUB_FILE_LIMIT=$((19 * 1024 * 1024 * 1024 / 10)) # 1.9 GiB
if [[ "${EDITION}" == desktop ]]; then
    default_target=ghcr.io/denishumen/alpha-os-desktop:stable
    iso_prefix=kinolune-os-desktop
    default_limit=$((39 * 1024 * 1024 * 1024 / 10)) # 3.9 GiB, a file on FAT32
else
    default_target=ghcr.io/denishumen/alpha-os:stable
    iso_prefix=kinolune-os
    default_limit="${GITHUB_FILE_LIMIT}"
fi

OUT_DIR="${1:-${WORK_DIR}/iso}"
VERSION="${VERSION:-0.0.0-dev.$(date -u +%Y%m%d%H%M%S)}"
PAYLOAD_TARGET="${PAYLOAD_TARGET:-${default_target}}"
PAYLOAD_IMAGE="${PAYLOAD_IMAGE:-}"
ISO_STORAGE="${ISO_STORAGE:-${WORK_DIR}/iso-storage}"
ISO_HELPER_NAME="${ISO_HELPER_NAME:-alpha-os-iso}"
# Fedora 45 (same release as the OS base): podman + image-builder/osbuild from Fedora.
ISO_HELPER_IMAGE="${ISO_HELPER_IMAGE:-docker.io/library/fedora:45@sha256:a7d72ba2745b100a3351087472e5ee7b2450af7cf331e7673007e3817612839c}"
MAX_ISO_BYTES="${MAX_ISO_BYTES:-${default_limit}}"
# <version>+<build> (os-version.sh); neither a tag nor a tidy file name can hold the "+".
INSTALLER_TAG="localhost/kinolune-installer:${VERSION/+/_}"
[[ "${EDITION}" == server ]] || INSTALLER_TAG+="-${EDITION}"
ISO_NAME="${iso_prefix}-${VERSION/+/_}-x86_64"

[[ "${VERSION}" =~ ^[0-9A-Za-z][0-9A-Za-z._-]{0,60}(\+[0-9a-z.]{1,40})?$ ]] || die "bad VERSION '${VERSION}'"
mkdir -p "${OUT_DIR}" "${ISO_STORAGE}" "${WORK_DIR}/iso-cache" "${WORK_DIR}/iso-tmp"
OUT_DIR="$(cd "${OUT_DIR}" && pwd)"

helper() { "${ENGINE}" exec -i "${ISO_HELPER_NAME}" "$@"; }

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: helper container ${ISO_HELPER_NAME} left running"
        return
    fi
    "${ENGINE}" rm -f "${ISO_HELPER_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Bind mounts are fixed when the helper is created. A helper kept by an earlier KEEP=1 run is
# reused only when it was started with the same image and mounts (a hash kept in a label);
# otherwise it would still write the ISO into the previous OUT_DIR.
HELPER_MOUNTS=(
    "/dev:/dev"
    "${ISO_STORAGE}:/var/lib/containers/storage"
    "${WORK_DIR}/iso-cache:/var/cache/image-builder"
    "${WORK_DIR}/iso-tmp:/var/tmp"
    "${DISTRO_DIR}:/src/distro:ro"
)
# The OS image needs the media server sources as its "media-src" context.
if [[ -z "${PAYLOAD_IMAGE}" ]]; then
    stage_media_src
    HELPER_MOUNTS+=("${MEDIA_SRC}:/src/media-src:ro")
    if [[ "${EDITION}" == desktop ]]; then
        rm -rf "${WORK_DIR}/app-rpm"
        mkdir -p "${WORK_DIR}/app-rpm"
        [[ -z "${APP_RPM:-}" ]] || cp "${APP_RPM}" "${WORK_DIR}/app-rpm/"
        HELPER_MOUNTS+=(
            "${WORK_DIR}/app-rpm:/src/app-rpm:ro"
            "$(cd "${DISTRO_DIR}/../packaging/linux" && pwd):/src/linux-repo:ro"
        )
    fi
fi
HELPER_MOUNTS+=(
    "${OUT_DIR}:/out"
)
HELPER_LABEL=io.kinolune.iso-helper.spec
HELPER_SPEC="$(printf '%s\n' "${ISO_HELPER_IMAGE}" "${HELPER_MOUNTS[@]}" | sha256sum | cut -c1-16)"

helper_state="$("${ENGINE}" inspect \
    -f "{{.State.Running}} {{index .Config.Labels \"${HELPER_LABEL}\"}}" \
    "${ISO_HELPER_NAME}" 2>/dev/null || true)"
if [[ "${helper_state}" == "true ${HELPER_SPEC}" ]]; then
    log "Reusing helper container ${ISO_HELPER_NAME}"
else
    if [[ "${helper_state}" == "true "* ]]; then
        log "Helper ${ISO_HELPER_NAME} has other mounts or image: recreating it"
    fi
    log "Starting helper container ${ISO_HELPER_NAME} (${ISO_HELPER_IMAGE})"
    "${ENGINE}" rm -f "${ISO_HELPER_NAME}" >/dev/null 2>&1 || true
    mount_args=()
    for m in "${HELPER_MOUNTS[@]}"; do mount_args+=(-v "${m}"); done
    "${ENGINE}" run -d --init --name "${ISO_HELPER_NAME}" --privileged --network host \
        --security-opt label=disable \
        --label "${HELPER_LABEL}=${HELPER_SPEC}" \
        "${mount_args[@]}" \
        "${ISO_HELPER_IMAGE}" sleep infinity >/dev/null
    helper bash -euc '
        dnf -y -q install --setopt=install_weak_deps=False podman image-builder squashfs-tools >/dev/null
        # Nested podman: no systemd and no delegated cgroup controllers in the helper.
        mkdir -p /etc/containers/containers.conf.d
        printf "[containers]\ncgroups = \"disabled\"\npids_limit = 0\n[engine]\ncgroup_manager = \"cgroupfs\"\nevents_logger = \"file\"\n" \
            > /etc/containers/containers.conf.d/50-helper.conf
        # Ubuntu hosts (24.04+, also GitHub runners) confine /usr/bin/bwrap by path with the
        # AppArmor profile bwrap-userns-restrict, which drops every capability of its
        # children: osbuild stages then cannot mount. AppArmor matches the resolved path,
        # so the binary moves to /usr/local/bin and /usr/bin/bwrap becomes a symlink.
        mv /usr/bin/bwrap /usr/local/bin/bwrap
        ln -s ../local/bin/bwrap /usr/bin/bwrap
        image-builder version | head -n 3'
fi

if [[ -z "${PAYLOAD_IMAGE}" ]]; then
    log "Building the OS image (payload, ${EDITION}), version ${VERSION}"
    key=()
    if [[ -n "${PA_TMDB_API_KEY:-}" ]]; then
        key=(--secret "id=tmdb,env=PA_TMDB_API_KEY" --build-arg MEDIA_KEY=given)
    else
        log "No PA_TMDB_API_KEY: the media server of this image finds no posters"
    fi
    edition_args=()
    if [[ "${EDITION}" == desktop ]]; then
        edition_args=(--target desktop
            --build-context app-rpm=/src/app-rpm
            --build-context linux-repo=/src/linux-repo
            --build-arg "KINOLUNE_VERSION=${KINOLUNE_VERSION:-}"
            --build-arg "KINOLUNE_CHANNEL=${KINOLUNE_CHANNEL:-beta}"
            --build-arg "KINOLUNE_FLATHUB=${KINOLUNE_FLATHUB:-yes}")
    fi
    # -e with a bare name: the value is taken from here and is in no command line.
    "${ENGINE}" exec -i ${key[0]:+-e PA_TMDB_API_KEY} "${ISO_HELPER_NAME}" \
        nice -n 10 podman build --isolation=chroot "${key[@]}" "${edition_args[@]}" \
        --build-arg "ALPHA_OS_VERSION=${VERSION}" \
        --build-arg "ALPHA_SIGNATURE_POLICY=${ALPHA_SIGNATURE_POLICY:-auto}" \
        ${ALPHA_IMAGE_REPO:+--build-arg "ALPHA_IMAGE_REPO=${ALPHA_IMAGE_REPO}"} \
        --build-context media-src=/src/media-src \
        --build-arg "MEDIA_JOBS=${MEDIA_JOBS:-4}" \
        --build-arg "KINOLUNE_ACCOUNT_URL=${KINOLUNE_ACCOUNT_URL:-}" \
        -f /src/distro/Containerfile -t "${PAYLOAD_TARGET}" /src/distro
else
    log "Payload: ${PAYLOAD_IMAGE} -> ${PAYLOAD_TARGET}"
    helper podman tag "${PAYLOAD_IMAGE}" "${PAYLOAD_TARGET}"
fi

log "Building the live installer image ${INSTALLER_TAG}"
helper nice -n 10 podman build --isolation=chroot \
    --build-arg "BASE_IMAGE=${BASE_IMAGE}" \
    --build-arg "ALPHA_OS_VERSION=${VERSION}" \
    --build-arg "ALPHA_EDITION=${EDITION}" \
    -f /src/distro/installer/Containerfile -t "${INSTALLER_TAG}" /src/distro

# BUG-388: what is inside, for collect-sources.py: the installed system and the live one.
helper bash -euc '
    for image in "$1" "$2"; do
        c="$(podman create "${image}" true)"
        podman cp "${c}:/usr/share/kinolune-os/sources/packages.tsv" - | tar -xO
        podman rm "${c}" >/dev/null
    done | { IFS= read -r head; printf "%s\n" "${head}"; grep -vxF "${head}" | LC_ALL=C sort -u; } > "/out/$3-packages.tsv"
    test "$(wc -l < "/out/$3-packages.tsv")" -gt 100
    ' _ "${PAYLOAD_TARGET}" "${INSTALLER_TAG}" "${ISO_NAME}"

log "image-builder generic-iso (payload ${PAYLOAD_TARGET})"
helper rm -rf /out/build
helper nice -n 10 image-builder build generic-iso \
    --bootc-ref "${INSTALLER_TAG}" \
    --bootc-installer-payload-ref "${PAYLOAD_TARGET}" \
    --bootc-default-fs ext4 \
    --output-dir /out/build --output-name "${ISO_NAME}" --progress verbose

iso="$(helper find /out/build -name '*.iso' -print -quit)"
[[ -n "${iso}" ]] || die "image-builder produced no ISO"
helper mv "${iso}" "/out/${ISO_NAME}.iso"
helper rm -rf /out/build
helper chown "$(id -u):$(id -g)" "/out/${ISO_NAME}.iso"
ISO="${OUT_DIR}/${ISO_NAME}.iso"
(cd "${OUT_DIR}" && sha256sum "${ISO_NAME}.iso" > "${ISO_NAME}.iso.sha256")

size="$(stat -c %s "${ISO}")"
{
    echo "iso: ${ISO_NAME}.iso"
    echo "edition: ${EDITION}"
    echo "size_bytes: ${size}"
    echo "size_mib: $((size / 1024 / 1024))"
    echo "limit_bytes: ${MAX_ISO_BYTES}"
    echo "payload: ${PAYLOAD_TARGET}"
    echo "installer: ${INSTALLER_TAG}"
    helper podman image inspect --format 'payload_digest: {{.Digest}}' "${PAYLOAD_TARGET}"
    helper bash -c "podman image inspect --format '{{.Size}}' '${PAYLOAD_TARGET}' | sed 's/^/payload_unpacked_bytes: /'"
    helper bash -c "podman image inspect --format '{{.Size}}' '${INSTALLER_TAG}' | sed 's/^/installer_unpacked_bytes: /'"
    # Squashfs parameters (compression, block size, duplicates found) of the live root.
    helper bash -euc "
        d=\$(mktemp -d); mount -o loop,ro '/out/${ISO_NAME}.iso' \"\$d\"
        ls -l \"\$d/LiveOS\" | sed 's/^/LiveOS: /'
        unsquashfs -s \"\$d/LiveOS/squashfs.img\" | grep -Ei 'compression|block size|duplicates|filesystem size' | sed 's/^/squashfs: /'
        umount \"\$d\""
} | tee "${OUT_DIR}/iso-info.txt"

log "ISO: ${ISO} ($((size / 1024 / 1024)) MiB)"
if (( size >= MAX_ISO_BYTES )); then
    die "ISO is ${size} bytes, the limit is ${MAX_ISO_BYTES} (docs/research/05 §6.3)"
fi
log "Size OK: below $((MAX_ISO_BYTES / 1024 / 1024)) MiB"
if (( size >= GITHUB_FILE_LIMIT )); then
    echo "note: over 1.9 GiB, one file of a GitHub release cannot hold it" | tee -a "${OUT_DIR}/iso-info.txt"
fi
