#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Build the NAS OS container image.
#   distro/scripts/build-image.sh [TAG] [VERSION]
# Defaults: TAG=localhost/alpha-os:dev, VERSION=0.0.0-dev.<timestamp>
# Env: ALPHA_SIGNATURE_POLICY=auto|enforce|off (see Containerfile), ALPHA_IMAGE_REPO,
#      MEDIA_JOBS (parallel jobs for the media server and its FFmpeg, default 4).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

TAG="${1:-localhost/alpha-os:dev}"
VERSION="${2:-0.0.0-dev.$(date -u +%Y%m%d%H%M%S)}"

# The media server (DIST-019) is built from the Cargo workspace of this
# repository: stage only what it needs (tracked and new files, the same set as
# packaging/server/Dockerfile.dockerignore) as the "media-src" build context.
REPO_DIR="$(cd "${DISTRO_DIR}/.." && pwd)"
MEDIA_SRC="${WORK_DIR}/media-src"
rm -rf "${MEDIA_SRC}"
mkdir -p "${MEDIA_SRC}"
git -C "${REPO_DIR}" ls-files -z --cached --others --exclude-standard -- \
        Cargo.toml Cargo.lock rust-toolchain.toml core server tools \
    | grep -zv -e '^tools/recognition-eval/external/' -e '/target/' -e '^tools/ffmpeg/\(\.cache\|build\|out\)/' \
    | (cd "${REPO_DIR}" && tar --null -T - -cf -) | tar -xf - -C "${MEDIA_SRC}"
[[ -f "${MEDIA_SRC}/server/Cargo.toml" ]] || die "media server sources were not staged"

log "Building ${TAG} (version ${VERSION}) with ${ENGINE}"
nice -n 10 "${ENGINE}" build \
    --build-context "media-src=${MEDIA_SRC}" \
    --build-arg "MEDIA_JOBS=${MEDIA_JOBS:-4}" \
    --build-arg "ALPHA_OS_VERSION=${VERSION}" \
    --build-arg "ALPHA_SIGNATURE_POLICY=${ALPHA_SIGNATURE_POLICY:-auto}" \
    ${ALPHA_IMAGE_REPO:+--build-arg "ALPHA_IMAGE_REPO=${ALPHA_IMAGE_REPO}"} \
    -f "${DISTRO_DIR}/Containerfile" \
    -t "${TAG}" \
    "${DISTRO_DIR}"
