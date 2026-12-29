#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# BUG-391: alpha-greenboot-unfinalized with a real grubenv and stand-ins for bootc and
# ostree, seconds, no VM. In the image (it has grub2-editenv and jq):
#
#   distro/tests/greenboot-unfinalized.sh IMAGE
#
# The whole story, a power cut during an update, is distro/tests/vm-iso-update.py --only cut.
set -euo pipefail
if [[ "${1:-}" != --inside ]]; then
    image="${1:?usage: greenboot-unfinalized.sh IMAGE}"
    here="$(cd "$(dirname "$0")/.." && pwd)"
    exec "${ENGINE:-docker}" run --rm --entrypoint bash -v "${here}:/distro:ro" "${image}" \
        /distro/tests/greenboot-unfinalized.sh --inside
fi

script=/distro/rootfs/usr/libexec/alpha/alpha-greenboot-unfinalized
t="$(mktemp -d)"
export GRUBENV="${t}/grubenv" PATH="${t}/bin:${PATH}"
mkdir "${t}/bin"
OLD="sha256:$(printf 'a%.0s' {1..64})" NEW="sha256:$(printf 'b%.0s' {1..64})"

# run BOOTED DEFAULT NOTE: one start of the machine; prints what is left of the note.
run() {
    printf '#!/bin/sh\necho '\''{"status":{"staged":null,"booted":{"image":{"imageDigest":"%s"}},"rollback":{"image":{"imageDigest":"sha256:0"}}}}'\''\n' "$1" > "${t}/bin/bootc"
    printf '#!/bin/sh\necho %s\n' "$2" > "${t}/bin/ostree"
    chmod +x "${t}/bin/"*
    rm -f "${GRUBENV}"
    grub2-editenv "${GRUBENV}" create
    grub2-editenv "${GRUBENV}" set fallback=1 boot_success=0
    [[ -z "$3" ]] || grub2-editenv "${GRUBENV}" set "greenboot_next_deployment_id=$3"
    bash "${script}" >&2
    grub2-editenv "${GRUBENV}" list | grep -q '^fallback=1$' || { echo "FAIL: other variables were touched" >&2; exit 1; }
    grub2-editenv "${GRUBENV}" list | sed -n 's/^greenboot_next_deployment_id=//p'
}
is() { # NAME GOT WANT
    [[ "$2" == "$3" ]] || { echo "FAIL: $1: note is '$2', expected '$3'" >&2; exit 1; }
    echo "OK $1"
}
is "interrupted before it was written: the note is dropped" "$(run "${OLD}" default "${NEW}")" ""
is "the new version runs: greenboot keeps its note" "$(run "${NEW}" default "${NEW}")" "${NEW}"
is "a real fallback to the old version: greenboot decides" "$(run "${OLD}" not-default "${NEW}")" "${NEW}"
is "bootc does not answer: nothing is touched" "$(run "" default "${NEW}")" "${NEW}"
is "ostree does not answer: nothing is touched" "$(run "${OLD}" "" "${NEW}")" "${NEW}"
is "no update was under way" "$(run "${OLD}" default "")" ""
echo "PASS: alpha-greenboot-unfinalized"
