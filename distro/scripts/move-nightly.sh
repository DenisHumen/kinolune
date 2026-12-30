#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Point :nightly at a published version (CI-022): the last job of distro.yml, after the VM
# tests of the same run have passed.
#   distro/scripts/move-nightly.sh REPO VERSION sha256:DIGEST
#
# By digest: the tag gets exactly the manifest that was pushed and signed. Never back: a red
# test of an old run that is started again and passes must not bring an older build to the
# machines that follow :nightly. The last part of a version is the number of the run
# (os-version.sh: 0.1.0-alpha.1+45.20261230.1700; images before BUG-428 have no "0.1.0-alpha.1+").
#
# Env: SKOPEO_TLS_VERIFY=false for a registry of the tests.
# Registry credentials must already be in place (`skopeo login`).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

REPO="${1:?image repository required}" VERSION="${2:?version required}" DIGEST="${3:?digest required}"
NEW="docker://${REPO}@${DIGEST}" TAG="docker://${REPO}:nightly" TLS="${SKOPEO_TLS_VERIFY:-true}"
FORM='^([0-9][0-9A-Za-z.-]*\+)?[0-9]+\.[0-9]{8}\.([0-9]+)$'
[[ "${DIGEST}" =~ ^sha256:[0-9a-f]{64}$ ]] || die "not a digest: ${DIGEST}"
[[ "${VERSION}" =~ ${FORM} ]] || die "not a version from main: ${VERSION}"
run="${BASH_REMATCH[2]}"

version_of() { skopeo inspect --tls-verify="${TLS}" --format '{{index .Labels "org.opencontainers.image.version"}}' "$1"; }
has="$(version_of "${NEW}")" || die "${REPO}@${DIGEST} cannot be read, :nightly stays"
[[ "${has}" == "${VERSION}" ]] || die "${DIGEST} is version '${has}', not ${VERSION}; :nightly stays"

if now="$(version_of "${TAG}" 2>"${TMPDIR:-/tmp}/move-nightly.err")"; then
    [[ "${now}" =~ ${FORM} ]] || die ":nightly is '${now}', it is not clear whether ${VERSION} is newer; :nightly stays"
    if (( BASH_REMATCH[2] > run )); then
        die ":nightly is already ${now}, newer than ${VERSION}; it stays"
    fi
elif ! grep -qiE 'manifest unknown|name unknown' "${TMPDIR:-/tmp}/move-nightly.err"; then
    cat "${TMPDIR:-/tmp}/move-nightly.err" >&2
    die ":nightly cannot be read, it stays"
fi

skopeo copy --all --preserve-digests --src-tls-verify="${TLS}" --dest-tls-verify="${TLS}" "${NEW}" "${TAG}"
got="$(skopeo inspect --tls-verify="${TLS}" --format '{{.Digest}}' "${TAG}")"
[[ "${got}" == "${DIGEST}" ]] || die ":nightly is ${got} after the move, expected ${DIGEST}"
log ":nightly -> ${VERSION} (${DIGEST}), before: ${now:-none}"
