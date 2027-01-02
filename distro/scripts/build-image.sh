#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Build an OS container image: Server (NAS, the default) or Desktop (DIST-042).
#   distro/scripts/build-image.sh [--desktop] [TAG] [VERSION]
# Defaults: TAG=localhost/alpha-os:dev (alpha-os-desktop:dev), VERSION=0.0.0-dev.<timestamp>
# Env: ALPHA_SIGNATURE_POLICY=auto|enforce|off (see Containerfile), ALPHA_IMAGE_REPO,
#      KINOLUNE_ACCOUNT_URL (the sign-in of the media server; without it there is none),
#      PA_TMDB_API_KEY (baked into the media server; without it there are no posters),
#      MEDIA_JOBS (parallel jobs for the media server and its FFmpeg, default 4).
# Desktop only: APP_RPM=file.rpm takes the app from a local package
#      (packaging/linux/build-packages.sh); otherwise it comes from the DNF repository
#      of the project, KINOLUNE_VERSION pins it and KINOLUNE_CHANNEL is beta or stable.
#      KINOLUNE_FLATHUB=no leaves Discover without Flathub (default: yes, DIST-060).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

EDITION=server
if [[ "${1:-}" == --desktop ]]; then
    EDITION=desktop
    shift
fi
VERSION="${2:-0.0.0-dev.$(date -u +%Y%m%d%H%M%S)}"

if [[ "${EDITION}" == desktop ]]; then
    TAG="${1:-localhost/alpha-os-desktop:dev}"
    app_rpm_dir="${WORK_DIR}/app-rpm"
    rm -rf "${app_rpm_dir}"
    mkdir -p "${app_rpm_dir}"
    if [[ -n "${APP_RPM:-}" ]]; then
        cp "${APP_RPM}" "${app_rpm_dir}/"
    fi
    args=(--target desktop
        --build-context "app-rpm=${app_rpm_dir}"
        --build-context "linux-repo=${DISTRO_DIR}/../packaging/linux"
        --build-arg "KINOLUNE_VERSION=${KINOLUNE_VERSION:-}"
        --build-arg "KINOLUNE_CHANNEL=${KINOLUNE_CHANNEL:-beta}"
        --build-arg "KINOLUNE_FLATHUB=${KINOLUNE_FLATHUB:-yes}")
else
    TAG="${1:-localhost/alpha-os:dev}"
    args=()
fi
# The media server is in both editions; on Desktop it is off until turned on (DIST-062).
stage_media_src
args+=(--build-context "media-src=${MEDIA_SRC}"
    --build-arg "MEDIA_JOBS=${MEDIA_JOBS:-4}"
    --build-arg "KINOLUNE_ACCOUNT_URL=${KINOLUNE_ACCOUNT_URL:-}")
if [[ -n "${PA_TMDB_API_KEY:-}" ]]; then
    args+=(--secret "id=tmdb,env=PA_TMDB_API_KEY" --build-arg MEDIA_KEY=given)
else
    log "No PA_TMDB_API_KEY: the media server of this image finds no posters"
fi

log "Building ${TAG} (${EDITION}, version ${VERSION}) with ${ENGINE}"
nice -n 10 "${ENGINE}" build \
    "${args[@]}" \
    --build-arg "ALPHA_OS_VERSION=${VERSION}" \
    --build-arg "ALPHA_SIGNATURE_POLICY=${ALPHA_SIGNATURE_POLICY:-auto}" \
    ${ALPHA_IMAGE_REPO:+--build-arg "ALPHA_IMAGE_REPO=${ALPHA_IMAGE_REPO}"} \
    -f "${DISTRO_DIR}/Containerfile" \
    -t "${TAG}" \
    "${DISTRO_DIR}"
