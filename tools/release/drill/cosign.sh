#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Runs in a Fedora container for key-drill.sh (DOC-009): cosign.sh <registry>
# Two throwaway cosign keys, tiny images, and the policy format of the OS
# image (containers/image, the stack bootc pulls updates with). skopeo makes
# the same keys and signatures as cosign v2, which Fedora does not package;
# cosign itself is tested by distro/tests/signature-policy.sh.
set -euo pipefail

reg="$1"
fail() { echo "FAIL: $*" >&2; exit 1; }
echo "== cosign key of the OS image"
dnf -y -q install skopeo >/dev/null 2>&1 || fail "dnf install skopeo"
w=/tmp/cosign; mkdir -p $w && cd $w
: >password
for k in old new; do skopeo generate-sigstore-key --output-prefix $k --passphrase-file password >/dev/null; done
mkdir -p /etc/containers/registries.d
printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$reg" >/etc/containers/registries.d/drill.yaml

image() { # name, key: an empty image signed with the key
    mkdir -p oci && rm -rf oci/* && echo "$1" >marker && tar -cf layer.tar marker
    local layer cfg man
    layer="$(sha256sum layer.tar | cut -d' ' -f1)"
    mkdir -p oci/blobs/sha256 && cp layer.tar "oci/blobs/sha256/$layer"
    printf '{"architecture":"amd64","os":"linux","rootfs":{"type":"layers","diff_ids":["sha256:%s"]},"config":{}}' "$layer" >cfg
    cfg="$(sha256sum cfg | cut -d' ' -f1)"; cp cfg "oci/blobs/sha256/$cfg"
    printf '{"schemaVersion":2,"mediaType":"application/vnd.oci.image.manifest.v1+json","config":{"mediaType":"application/vnd.oci.image.config.v1+json","digest":"sha256:%s","size":%s},"layers":[{"mediaType":"application/vnd.oci.image.layer.v1.tar","digest":"sha256:%s","size":%s}]}' \
        "$cfg" "$(stat -c %s cfg)" "$layer" "$(stat -c %s layer.tar)" >manifest
    man="$(sha256sum manifest | cut -d' ' -f1)"; cp manifest "oci/blobs/sha256/$man"
    printf '{"schemaVersion":2,"manifests":[{"mediaType":"application/vnd.oci.image.manifest.v1+json","digest":"sha256:%s","size":%s}]}' "$man" "$(stat -c %s manifest)" >oci/index.json
    echo '{"imageLayoutVersion":"1.0.0"}' >oci/oci-layout
    skopeo copy -q --insecure-policy --dest-tls-verify=false --sign-by-sigstore-private-key "$2.private" \
        --sign-passphrase-file password oci:oci "docker://$reg/os:$1"
}
policy() { # keys the installed system trusts
    local keys; keys="$(printf '"%s",' "$@")"
    printf '{"default":[{"type":"reject"}],"transports":{"docker":{"%s/os":[{"type":"sigstoreSigned","keyPaths":[%s],"signedIdentity":{"type":"matchRepository"}}]},"dir":{"":[{"type":"insecureAcceptAnything"}]}}}' \
        "$reg" "${keys%,}" >policy.json
}
pull() { rm -rf out; skopeo --policy policy.json copy -q --src-tls-verify=false "docker://$reg/os:$1" dir:out; }
expect() { # accept|refuse, image, what
    if pull "$2" >pull.log 2>&1; then got=accept; else got=refuse; fi
    [ "$got" = "$1" ] || { cat pull.log >&2; fail "$3: $got, expected $1"; }
    echo "  ok: $got: $3"
}
image v1 old
image v2 new
policy $w/old.pub
expect accept v1 "device with the old key, image signed with the old one"
expect refuse v2 "device with the old key, image signed with the new one: the update stops"
policy $w/old.pub $w/new.pub
expect accept v1 "device with both keys, image signed with the old one"
expect accept v2 "device with both keys, image signed with the new one"
policy $w/new.pub
expect accept v2 "device after the change, image signed with the new one"
expect refuse v1 "device after the change, image signed with the retired one"
