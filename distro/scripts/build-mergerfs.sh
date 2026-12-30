#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Builds mergerfs (ISC), which Fedora does not have, from its pinned release into OUT: the media
# archive of disks of different sizes (DIST-023). Runs in a build stage of distro/Containerfile
# and in admin/tests/archive-container.sh, never on a developer's machine.
#
#   build-mergerfs.sh OUT      needs: gcc-c++ make curl tar gzip
set -euo pipefail

VERSION=2.42.0
SHA256=546d6eed694d48ef13e058a46c6fb3da34dc9dfc48ee51af6487f353787780bd

out="${1:?where to}"
src="$(mktemp -d)"
trap 'rm -rf "${src}"' EXIT
curl -fsSL --retry 3 -o "${src}/mergerfs.tar.gz" \
    "https://github.com/trapexit/mergerfs/releases/download/${VERSION}/mergerfs-${VERSION}.tar.gz"
echo "${SHA256}  ${src}/mergerfs.tar.gz" | sha256sum -c --quiet
tar -xzf "${src}/mergerfs.tar.gz" -C "${src}" --no-same-owner
cd "${src}/mergerfs-${VERSION}"
make -j"${JOBS:-4}" >"${src}/log" 2>&1 || { tail -40 "${src}/log"; exit 1; }
# Only what mounts: no tools that ask questions of the network, no preload library.
install -s -D -m 0755 build/mergerfs "${out}/usr/bin/mergerfs"
ln -sfn mergerfs "${out}/usr/bin/mount.mergerfs"
install -D -m 0644 LICENSE "${out}/usr/share/licenses/mergerfs/LICENSE"
