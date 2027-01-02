#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# move-nightly.sh against a real registry of its own (CI-022): when :nightly moves and, above
# all, when it stays. Nothing leaves this machine.
#
#   distro/tests/move-nightly.sh       # ~1 min; ENGINE=docker|podman, NAME, PORT
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

NAME="${NAME:-kinolune-nightly-test}" PORT="${PORT:-5077}"
SKOPEO="${SKOPEO_IMAGE:-quay.io/skopeo/stable:latest}"
clean() { "${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true; }
clean; trap clean EXIT
"${ENGINE}" run -d --name "${NAME}" -p "127.0.0.1:${PORT}:5000" docker.io/library/registry:2 >/dev/null
in_net() { "${ENGINE}" run --rm --network "container:${NAME}" -e SKOPEO_TLS_VERIFY=false -v "${DISTRO_DIR}:/src/distro:ro" --entrypoint "$1" "${SKOPEO}" "${@:2}"; }
repo=localhost:5000/os
digest() { in_net skopeo inspect --tls-verify=false --format '{{.Digest}}' "docker://${repo}:$1" 2>/dev/null || echo none; }
build() { # VERSION [TAG]
    printf 'FROM scratch\nLABEL org.opencontainers.image.version="%s"\nCOPY v /v\n' "$1" > "${dir}/Dockerfile"; echo "$1" > "${dir}/v"
    "${ENGINE}" build -q -t "localhost:${PORT}/os:${2:-${1#*+}}" "${dir}" >/dev/null; "${ENGINE}" push -q "localhost:${PORT}/os:${2:-${1#*+}}" >/dev/null
    "${ENGINE}" rmi "localhost:${PORT}/os:${2:-${1#*+}}" >/dev/null 2>&1 || true
}
dir="$(mktemp -d)"
move() { in_net bash /src/distro/scripts/move-nightly.sh "$@"; }
is() { [[ "$(digest nightly)" == "$2" ]] || die "$1: :nightly is $(digest nightly), expected $2"; log "OK $1"; }
stays() { # WHAT ARGS...
    local what="$1" before; shift; before="$(digest nightly)"
    if move "$@" >/dev/null 2>&1; then die "${what}: accepted"; fi
    is "${what}: refused, :nightly stays" "${before}"
}
one=45.20261225.10 two=45.20261226.11 ten=45.20270101.100
build "${one}"; build "${two}"; build "${ten}"; build odd odd
d1="$(digest "${one}")" d2="$(digest "${two}")" d10="$(digest "${ten}")"

move "${repo}" "${one}" "${d1}" >/dev/null; is "the first :nightly there is" "${d1}"
move "${repo}" "${two}" "${d2}" >/dev/null; is "a newer build" "${d2}"
move "${repo}" "${two}" "${d2}" >/dev/null; is "the same build once more" "${d2}"
stays "an older run started again" "${repo}" "${one}" "${d1}"
move "${repo}" "${ten}" "${d10}" >/dev/null; is "run 100 is newer than run 11" "${d10}"
stays "run 11 after run 100" "${repo}" "${two}" "${d2}"
# From now on the label is <version>+<build>, the tag the build (BUG-428).
full=0.1.0-alpha.1+45.20270102.101 old=0.1.0-alpha.1+45.20261231.99
build "${full}"; build "${old}"; dfull="$(digest "${full#*+}")" dold="$(digest "${old#*+}")"
stays "an older build with a version" "${repo}" "${old}" "${dold}"
stays "the build without its version" "${repo}" "${full#*+}" "${dfull}"
move "${repo}" "${full}" "${dfull}" >/dev/null; is "version and build after a build alone" "${dfull}"
stays "a build alone, older" "${repo}" "${ten}" "${d10}"
stays "a digest that is not this version" "${repo}" 45.20270102.101 "${d1}"
stays "a digest that is not there" "${repo}" 45.20270102.101 "sha256:$(printf '0%.0s' {1..64})"
stays "no digest" "${repo}" 45.20270102.101 ""
stays "a tag instead of a digest" "${repo}" 45.20270102.101 "${ten}"
stays "a release version" "${repo}" 1.2.3 "${d10}"
stays "a registry that does not answer" localhost:1/os "${ten}" "${d10}"
in_net skopeo copy --src-tls-verify=false --dest-tls-verify=false "docker://${repo}:odd" "docker://${repo}:nightly" >/dev/null
stays "a :nightly of unknown age" "${repo}" "${ten}" "${d10}"
rm -r "${dir}"
log "ALL CHECKS PASSED"
