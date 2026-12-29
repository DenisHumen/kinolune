#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Move the pinned base image to the current one (BUG-390).
#
#   distro/scripts/update-base.sh            # the digest behind :<major> in our mirror
#   distro/scripts/update-base.sh sha256:…   # this one
#
# The pin is why every build is the same; it is also why fixes of Fedora stay out until
# somebody moves it. .github/workflows/distro-base.yml does that every week by a PR.
# Rewrites both Containerfiles, prints the old and the new digest; nothing to do: exit 0.
set -euo pipefail
cd "$(dirname "$0")/../.."
FILES=(distro/Containerfile distro/installer/Containerfile)

line="$(sed -n 's/^ARG BASE_IMAGE=//p' "${FILES[0]}")"
[[ "${line}" =~ ^ghcr\.io/([a-z0-9._/-]+):([0-9]+)@(sha256:[0-9a-f]{64})$ ]] || { echo "unexpected BASE_IMAGE: ${line}" >&2; exit 1; }
repo="${BASH_REMATCH[1]}" major="${BASH_REMATCH[2]}" old="${BASH_REMATCH[3]}"

new="${1:-}"
if [[ -z "${new}" ]]; then
    token="$(curl -fsS "https://ghcr.io/token?scope=repository:${repo}:pull" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
    new="$(curl -fsSI -H "Authorization: Bearer ${token}" \
        -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json" \
        "https://ghcr.io/v2/${repo}/manifests/${major}" | tr -d '\r' | sed -n 's/^docker-content-digest: //Ip')"
fi
[[ "${new}" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "no digest for ${repo}:${major}: '${new}'" >&2; exit 1; }
if [[ "${new}" == "${old}" ]]; then
    echo "up to date: ${old}"
    exit 0
fi
for f in "${FILES[@]}"; do
    grep -q "@${old}\$" "${f}" || { echo "${f} pins another base image" >&2; exit 1; }
done
sed -i "s|@${old}\$|@${new}|" "${FILES[@]}"
echo "old: ${old}"
echo "new: ${new}"
