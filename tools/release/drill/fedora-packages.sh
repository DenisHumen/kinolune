#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Which packages of the OS image the next Fedora does not have (DOC-009,
# docs/dev/runbooks/fedora-major.md). Runs in a Fedora container:
#
#   docker run --rm -v "$PWD:/src:ro" fedora:latest \
#       bash /src/tools/release/drill/fedora-packages.sh 46 [rawhide]
#
# The second argument reads the package lists of rawhide: a release that has
# not branched yet has none of its own.
set -euo pipefail

want="${1:?Fedora version, e.g. 46}"
src="${PA_DRILL_SRC:-/src}"
args=(-y -q --refresh "--releasever=$want")
if [ "${2:-}" = rawhide ]; then
    dnf -y -q install fedora-repos-rawhide >/dev/null
    args=(-y -q --releasever=rawhide '--repo=rawhide')
fi
got="$(dnf "${args[@]}" repoquery --latest-limit=1 --qf '%{version}\n' fedora-release-common | tail -n1)"
[ "$got" = "$want" ] || { echo "these are the lists of Fedora ${got:-?}, not $want" >&2; exit 2; }

missing=0 total=0
while read -r name; do
    total=$((total + 1))
    if [ -z "$(dnf "${args[@]}" repoquery --whatprovides "$name" 2>/dev/null)" ]; then
        echo "missing in Fedora $want: $name"
        missing=$((missing + 1))
    fi
done < <(cat "$src"/distro/packages.txt "$src"/distro/desktop/packages.txt ${PA_DRILL_EXTRA:+"$PA_DRILL_EXTRA"} | sed 's/#.*//; s/[[:space:]]//g' | grep . | sort -u)
[ "$total" -gt 0 ] || { echo "no packages read" >&2; exit 2; }
echo "Fedora $want: $((total - missing)) of $total packages found"
[ "$missing" = 0 ]
